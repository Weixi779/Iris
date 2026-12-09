//
//  ImageAnimationFramePool.swift
//  IrisAnimation
//
//  Created by weixi on 2026/12/6.
//  Copyright © 2026 Iris. All rights reserved.
//

@MainActor
package final class ImageAnimationFramePool {
    /// One generation of active players for an animation instance.
    package final class Playback {
        fileprivate let tasks = InFlightTasks<Int, PlatformImage>()
        fileprivate var identity: ImageAnimationIdentityToken?
        fileprivate var retainsFrames = false
        fileprivate var playerCount = 1
        fileprivate let order: Int
        fileprivate var frameByteCounts: [Int]
        fileprivate var wholeByteCount: Int?

        fileprivate init(identity: ImageAnimationIdentityToken, order: Int, frameByteCounts: [Int]) {
            self.identity = identity
            self.order = order
            self.frameByteCounts = frameByteCounts
            wholeByteCount = frameByteCounts.isEmpty ? nil : frameByteCounts.reduce(0, +)
        }

        fileprivate func recordByteCount(_ cost: Int, at index: Int) -> Bool {
            guard let wholeByteCount,
                  frameByteCounts.indices.contains(index),
                  cost != frameByteCounts[index]
            else { return false }
            let (total, overflow) = (wholeByteCount - frameByteCounts[index]).addingReportingOverflow(cost)
            frameByteCounts[index] = cost
            self.wholeByteCount = overflow ? nil : total
            return true
        }
    }

    private struct RetainedFrame {
        let image: PlatformImage
        let byteCount: Int
    }

    private final class RetainedAnimation {
        weak var identity: ImageAnimationIdentityToken?
        var frames: [Int: RetainedFrame] = [:]
        let order: Int
        var wholeByteCount: Int

        init(identity: ImageAnimationIdentityToken, order: Int, wholeByteCount: Int) {
            self.identity = identity
            self.order = order
            self.wholeByteCount = wholeByteCount
        }
    }

    private let byteLimit: Int
    private let memory: ImageMemoryBudget?
    private let onWaiterRegistered: (() -> Void)?
    private var playbacks: [ObjectIdentifier: Playback] = [:]
    private var retainedAnimations: [ObjectIdentifier: RetainedAnimation] = [:]
    private var idleAnimations: Set<ObjectIdentifier> = []
    private var nextPlaybackOrder = 0
    package private(set) var retainedByteCount = 0

    package init(
        byteLimit: Int = 8 * 1024 * 1024,
        memory: ImageMemoryBudget? = nil,
        onWaiterRegistered: (() -> Void)? = nil,
    ) {
        precondition(byteLimit >= 0)
        self.byteLimit = memory?.configuration.animationFrameByteLimit ?? byteLimit
        self.memory = memory
        self.onWaiterRegistered = onWaiterRegistered
        memory?.attachFramePool(self)
    }

    package func join(_ animation: ImageAnimation) -> Playback? {
        guard animation.sharesDecodedFrames else { return nil }
        discardExpiredAnimations()
        let identity = animation.instanceIdentity
        if let playback = playbacks[identity] {
            playback.playerCount += 1
            return playback
        }

        let playback = Playback(
            identity: animation.identityToken,
            order: nextPlaybackOrder,
            frameByteCounts: estimatedFrameByteCounts(animation),
        )
        nextPlaybackOrder += 1
        if let retained = retainedAnimations[identity] {
            for (index, frame) in retained.frames {
                _ = playback.recordByteCount(frame.byteCount, at: index)
            }
            retained.wholeByteCount = playback.wholeByteCount ?? Int.max
        }
        playbacks[identity] = playback
        idleAnimations.remove(identity)
        selectActiveAnimations()
        return playback
    }

    package func leave(_ playback: Playback) {
        playback.playerCount -= 1
        guard playback.playerCount == 0, let identity = playback.identity else { return }

        let animation = ObjectIdentifier(identity)
        playbacks.removeValue(forKey: animation)
        playback.identity = nil
        if retainedAnimations[animation] != nil {
            idleAnimations.insert(animation)
        }
        playback.tasks.cancelAll()
        selectActiveAnimations()
    }

    package func frame(
        at index: Int,
        for playback: Playback?,
        using reader: any ImageFrameReader,
    ) async throws -> PlatformImage {
        try Task.checkCancellation()
        guard let playback else { return try await reader.frame(at: index) }
        // Copy the identifier here so a suspended request doesn't keep the source token alive.
        guard let animation = playback.identity.map(ObjectIdentifier.init) else { throw CancellationError() }

        if let frame = retainedAnimations[animation]?.frames[index] {
            return frame.image
        }

        let waiter = playback.tasks.join(index) { execution in
            Task { [generation = memory?.writeGeneration] in
                await decodeFrame(
                    at: index,
                    using: reader,
                    playback: playback,
                    execution: execution,
                    generation: generation,
                )
            }
        }
        defer { playback.tasks.leave(waiter, for: index) }
        onWaiterRegistered?()
        return try await waiter.value(isolation: MainActor.shared)
    }

    private func decodeFrame(
        at index: Int,
        using reader: any ImageFrameReader,
        playback: Playback,
        execution: InFlightTasks<Int, PlatformImage>.Execution,
        generation: UInt64?,
    ) async {
        let result: Result<PlatformImage, any Error>
        do {
            try Task.checkCancellation()
            result = .success(try await reader.frame(at: index))
        } catch {
            result = .failure(error)
        }

        guard playback.tasks.finish(execution, for: index, with: result),
              byteLimit > 0,
              memory?.allowsWrite(generation) ?? true,
              let identity = playback.identity,
              playback.frameByteCounts.indices.contains(index),
              case let .success(frame) = result,
              let cost = frame.rasterByteCount,
              cost > 0
        else { return }

        let key = ObjectIdentifier(identity)
        // Actual bitmap strides can change which complete animations fit.
        if playback.recordByteCount(cost, at: index) {
            retainedAnimations[key]?.wholeByteCount = playback.wholeByteCount ?? Int.max
            selectActiveAnimations()
        }
        guard playback.retainsFrames,
              let wholeByteCount = playback.wholeByteCount,
              retainedAnimations[key]?.frames[index] == nil
        else { return }

        discardExpiredAnimations()
        guard makeRoom(for: cost) else { return }
        let retained = retainedAnimations[key] ?? RetainedAnimation(
            identity: identity,
            order: playback.order,
            wholeByteCount: wholeByteCount,
        )
        retained.frames[index] = RetainedFrame(image: frame, byteCount: cost)
        retainedAnimations[key] = retained
        retainedByteCount += cost
    }

    private func estimatedFrameByteCounts(_ animation: ImageAnimation) -> [Int] {
        var remaining = byteLimit
        var costs: [Int] = []
        for index in 0 ..< animation.frameCount {
            guard let cost = animation.estimatedDecodedByteCount(at: index), cost <= remaining else { return [] }
            costs.append(cost)
            remaining -= cost
        }
        return costs
    }

    private func selectActiveAnimations() {
        let candidates = playbacks.values.sorted { lhs, rhs in
            let left = lhs.wholeByteCount ?? Int.max
            let right = rhs.wholeByteCount ?? Int.max
            if left != right { return left < right }
            if lhs.retainsFrames != rhs.retainsFrames { return lhs.retainsFrames }
            return lhs.order < rhs.order
        }
        var remaining = byteLimit
        for playback in candidates {
            if let cost = playback.wholeByteCount, cost <= remaining {
                playback.retainsFrames = true
                remaining -= cost
            } else {
                playback.retainsFrames = false
            }
        }
    }

    private func makeRoom(for cost: Int) -> Bool {
        let remaining = byteLimit - cost
        guard retainedByteCount > remaining else { return true }

        // Leave previously decoded frames available until a write needs their space.
        let victims = retainedAnimations.filter { playbacks[$0.key]?.retainsFrames != true }.sorted { lhs, rhs in
            let leftIdle = idleAnimations.contains(lhs.key)
            let rightIdle = idleAnimations.contains(rhs.key)
            if leftIdle != rightIdle { return leftIdle }
            if lhs.value.wholeByteCount != rhs.value.wholeByteCount { return lhs.value.wholeByteCount > rhs.value.wholeByteCount }
            return lhs.value.order < rhs.value.order
        }
        for (identity, _) in victims where retainedByteCount > remaining {
            removeRetainedAnimation(identity)
        }
        return retainedByteCount <= remaining
    }

    private func discardExpiredAnimations() {
        for identity in idleAnimations {
            guard let retained = retainedAnimations[identity], retained.identity == nil else { continue }
            removeRetainedAnimation(identity)
        }
    }

    private func removeRetainedAnimation(_ identity: ObjectIdentifier) {
        guard let retained = retainedAnimations.removeValue(forKey: identity) else { return }
        retainedByteCount -= retained.frames.values.reduce(0) { $0 + $1.byteCount }
        idleAnimations.remove(identity)
    }
}

extension ImageAnimationFramePool: ImageMemoryCacheParticipant {
    package func removeAllCachedImages() {
        retainedAnimations.removeAll()
        idleAnimations.removeAll()
        retainedByteCount = 0
    }
}
