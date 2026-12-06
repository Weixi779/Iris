//
//  ImageAnimationFramePool.swift
//  IrisAnimation
//
//  Created by weixi on 2026/12/6.
//  Copyright © 2026 Iris. All rights reserved.
//

import Iris

@MainActor
public final class ImageAnimationFramePool {
    static let shared = ImageAnimationFramePool()

    /// One player's membership in an active generation.
    final class Playback {
        fileprivate let group: ActiveAnimation

        fileprivate init(group: ActiveAnimation) {
            self.group = group
        }
    }

    fileprivate struct Window: Equatable {
        let current: Int
        let next: Int?
    }

    /// One decode generation and the union of its players' windows.
    fileprivate final class ActiveAnimation {
        fileprivate let tasks = InFlightTasks<Int, PlatformImage>()
        fileprivate var animation: ImageAnimation?
        fileprivate let identity: ObjectIdentifier
        fileprivate let order: Int
        fileprivate var fullByteCount: Int?
        fileprivate var measuredByteCounts: [Int: Int] = [:]
        fileprivate var retainsWholeAnimation = false
        fileprivate private(set) var windows: [ObjectIdentifier: Window] = [:]
        fileprivate private(set) var windowIndices: Set<Int> = []

        fileprivate init(animation: ImageAnimation, order: Int) {
            self.animation = animation
            identity = animation.instanceIdentity
            self.order = order
        }

        fileprivate func byteCount(at index: Int) -> Int? {
            measuredByteCounts[index] ?? animation?.estimatedDecodedByteCount(at: index)
        }

        @discardableResult
        fileprivate func setWindow(_ window: Window?, for player: Playback) -> Bool {
            let key = ObjectIdentifier(player)
            guard windows[key] != window else { return false }
            windows[key] = window
            windowIndices = windows.values.reduce(into: []) { indices, window in
                indices.insert(window.current)
                if let next = window.next { indices.insert(next) }
            }
            return true
        }
    }

    private struct FrameKey: Hashable {
        let animation: ObjectIdentifier
        let index: Int
    }

    private struct RetainedFrame {
        let image: PlatformImage
        let byteCount: Int
    }

    private final class RetainedAnimation {
        weak var identity: ImageAnimationIdentityToken?
        var frames: [Int: RetainedFrame] = [:]

        init(identity: ImageAnimationIdentityToken) {
            self.identity = identity
        }
    }

    private let byteLimit: Int
    private let onWaiterRegistered: (() -> Void)?
    private var activeAnimations: [ObjectIdentifier: ActiveAnimation] = [:]
    private var nextOrder = 0
    private var retainedAnimations: [ObjectIdentifier: RetainedAnimation] = [:]
    private var idleAnimations: Set<ObjectIdentifier> = []
    private var recency = CacheRecency<FrameKey>()
    private(set) var retainedByteCount = 0

    /// Share a pool across renderers to coalesce their requests for the same frame.
    /// A zero frame share keeps coalescing enabled and disables frame retention.
    public convenience init(memoryConfiguration: ImageMemoryConfiguration) {
        self.init(byteLimit: memoryConfiguration.animationFrameByteLimit)
    }

    init(
        byteLimit: Int = 8 * 1024 * 1024,
        onWaiterRegistered: (() -> Void)? = nil,
    ) {
        precondition(byteLimit >= 0)
        self.byteLimit = byteLimit
        self.onWaiterRegistered = onWaiterRegistered
    }

    func join(_ animation: ImageAnimation, current: Int = 0, next: Int? = nil) -> Playback? {
        guard animation.sharesDecodedFrames else { return nil }
        discardExpiredAnimations()
        let identity = animation.instanceIdentity
        let group = activeAnimations[identity] ?? ActiveAnimation(animation: animation, order: nextOrder)
        let playback = Playback(group: group)
        if group.windows.isEmpty {
            if let retained = retainedAnimations[identity] {
                for (index, frame) in retained.frames where frame.byteCount != animation.estimatedDecodedByteCount(at: index) {
                    group.measuredByteCounts[index] = frame.byteCount
                }
            }
            group.fullByteCount = estimatedByteCount(for: 0 ..< animation.frameCount, in: group)
            activeAnimations[identity] = group
            nextOrder += 1
        }
        idleAnimations.remove(identity)
        group.setWindow(Window(current: current, next: next), for: playback)
        rebalance()
        return playback
    }

    func updateWindow(for playback: Playback?, current: Int, next: Int?) {
        guard let playback, playback.group.windows[ObjectIdentifier(playback)] != nil,
              playback.group.setWindow(Window(current: current, next: next), for: playback)
        else { return }

        rebalance()
    }

    func leave(_ playback: Playback) {
        let group = playback.group
        guard group.setWindow(nil, for: playback) else { return }

        if group.windows.isEmpty {
            activeAnimations.removeValue(forKey: group.identity)
            group.animation = nil
            if retainedAnimations[group.identity] != nil { idleAnimations.insert(group.identity) }
            group.tasks.cancelAll()
        }
        rebalance()
    }

    func frame(
        at index: Int,
        for playback: Playback?,
        using reader: any ImageFrameReader,
    ) async throws -> PlatformImage {
        try Task.checkCancellation()
        guard let playback else { return try await reader.frame(at: index) }
        let group = playback.group
        guard group.windows[ObjectIdentifier(playback)] != nil else { throw CancellationError() }

        if let frame = retainedAnimations[group.identity]?.frames[index] {
            recency.touch(FrameKey(animation: group.identity, index: index))
            return frame.image
        }

        let waiter = group.tasks.join(index) { execution in
            Task {
                await decodeFrame(at: index, using: reader, group: group, execution: execution)
            }
        }
        defer { group.tasks.leave(waiter, for: index) }
        onWaiterRegistered?()
        return try await waiter.value(isolation: MainActor.shared)
    }

    private func decodeFrame(
        at index: Int,
        using reader: any ImageFrameReader,
        group: ActiveAnimation,
        execution: InFlightTasks<Int, PlatformImage>.Execution,
    ) async {
        let result: Result<PlatformImage, any Error>
        do {
            try Task.checkCancellation()
            result = .success(try await reader.frame(at: index))
        } catch {
            result = .failure(error)
        }

        guard group.tasks.finish(execution, for: index, with: result),
              byteLimit > 0,
              let animation = group.animation,
              case let .success(frame) = result,
              let cost = frame.rasterByteCount,
              cost > 0
        else { return }

        if group.byteCount(at: index) != cost {
            group.measuredByteCounts[index] = cost == animation.estimatedDecodedByteCount(at: index) ? nil : cost
            group.fullByteCount = estimatedByteCount(for: 0 ..< animation.frameCount, in: group)
            rebalance()
        }

        let inWindow = group.windowIndices.contains(index)
        guard cost <= byteLimit, inWindow || group.retainsWholeAnimation else { return }
        retain(frame, byteCount: cost, at: index, for: animation.identityToken, inWindow: inWindow)
    }

    private func estimatedByteCount(for indices: some Sequence<Int>, in group: ActiveAnimation) -> Int? {
        var total = 0
        for index in indices {
            guard let cost = group.byteCount(at: index), cost <= byteLimit - total else {
                return nil
            }
            total += cost
        }
        return total
    }

    private func rebalance() {
        guard byteLimit > 0 else { return }

        let estimates = activeAnimations.values.map { group in
            let eligibleIndices = group.windowIndices.lazy.filter { (group.byteCount(at: $0) ?? 0) <= self.byteLimit }
            let windowBytes = estimatedByteCount(for: eligibleIndices, in: group) ?? byteLimit
            return (group: group, windowBytes: windowBytes)
        }
        var remaining = estimates.reduce(byteLimit) { max(0, $0 - $1.windowBytes) }
        let smallestFirst = estimates.sorted {
            let lhs = $0.group.fullByteCount ?? Int.max
            let rhs = $1.group.fullByteCount ?? Int.max
            if lhs != rhs { return lhs < rhs }
            if $0.group.retainsWholeAnimation != $1.group.retainsWholeAnimation { return $0.group.retainsWholeAnimation }
            return $0.group.order < $1.group.order
        }
        for (group, windowBytes) in smallestFirst {
            if let fullByteCount = group.fullByteCount, fullByteCount - windowBytes <= remaining {
                remaining -= fullByteCount - windowBytes
                group.retainsWholeAnimation = true
            } else {
                group.retainsWholeAnimation = false
                guard let retained = retainedAnimations[group.identity] else { continue }
                for index in retained.frames.keys where !group.windowIndices.contains(index) {
                    removeFrame(for: FrameKey(animation: group.identity, index: index))
                }
            }
        }
    }

    private func retain(
        _ image: PlatformImage,
        byteCount cost: Int,
        at index: Int,
        for identity: ImageAnimationIdentityToken,
        inWindow: Bool,
    ) {
        discardExpiredAnimations()
        guard makeRoom(for: cost, inWindow: inWindow) else { return }
        let animation = ObjectIdentifier(identity)
        let retained = retainedAnimations[animation] ?? RetainedAnimation(identity: identity)
        retained.frames[index] = RetainedFrame(image: image, byteCount: cost)
        retainedAnimations[animation] = retained
        recency.touch(FrameKey(animation: animation, index: index))
        retainedByteCount += cost
    }

    private func makeRoom(for cost: Int, inWindow: Bool) -> Bool {
        let remaining = byteLimit - cost
        guard retainedByteCount > remaining else { return true }
        if !inWindow {
            let occupiedByWindows = activeAnimations.values.reduce(0) { total, group in
                group.windowIndices.reduce(total) { total, index in
                    total + (retainedAnimations[group.identity]?.frames[index]?.byteCount ?? 0)
                }
            }
            guard occupiedByWindows <= remaining else { return false }
        }

        var candidate = recency.oldest
        while retainedByteCount > remaining, !idleAnimations.isEmpty, let key = candidate {
            candidate = recency.next(after: key)
            if idleAnimations.contains(key.animation) { removeFrame(for: key) }
        }
        candidate = recency.oldest
        while retainedByteCount > remaining, let key = candidate {
            candidate = recency.next(after: key)
            if windowContains(key) == false { removeFrame(for: key) }
        }
        while inWindow, retainedByteCount > remaining, let oldest = recency.oldest {
            removeFrame(for: oldest)
        }
        return retainedByteCount <= remaining
    }

    private func windowContains(_ key: FrameKey) -> Bool {
        activeAnimations[key.animation]?.windowIndices.contains(key.index) == true
    }

    private func discardExpiredAnimations() {
        for animation in idleAnimations {
            guard let retained = retainedAnimations[animation], retained.identity == nil else { continue }
            for index in retained.frames.keys {
                removeFrame(for: FrameKey(animation: animation, index: index))
            }
        }
    }

    private func removeFrame(for key: FrameKey) {
        guard let retained = retainedAnimations[key.animation],
              let frame = retained.frames.removeValue(forKey: key.index) else { return }
        recency.remove(key)
        retainedByteCount -= frame.byteCount
        if retained.frames.isEmpty {
            retainedAnimations.removeValue(forKey: key.animation)
            idleAnimations.remove(key.animation)
        }
    }
}
