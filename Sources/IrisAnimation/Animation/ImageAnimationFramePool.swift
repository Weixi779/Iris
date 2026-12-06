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

    /// One generation of active players for an animation instance.
    final class Playback {
        fileprivate let tasks = InFlightTasks<Int, PlatformImage>()
        fileprivate var identity: ImageAnimationIdentityToken?
        fileprivate let retainsFrames: Bool
        fileprivate var playerCount = 1

        fileprivate init(identity: ImageAnimationIdentityToken, retainsFrames: Bool) {
            self.identity = identity
            self.retainsFrames = retainsFrames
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
    private var playbacks: [ObjectIdentifier: Playback] = [:]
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

    func join(_ animation: ImageAnimation) -> Playback? {
        guard animation.sharesDecodedFrames else { return nil }
        discardExpiredAnimations()
        let identity = animation.instanceIdentity
        if let playback = playbacks[identity] {
            playback.playerCount += 1
            return playback
        }

        let playback = Playback(identity: animation.identityToken, retainsFrames: fitsInBudget(animation))
        playbacks[identity] = playback
        idleAnimations.remove(identity)
        return playback
    }

    func leave(_ playback: Playback) {
        playback.playerCount -= 1
        guard playback.playerCount == 0, let identity = playback.identity else { return }

        let animation = ObjectIdentifier(identity)
        playbacks.removeValue(forKey: animation)
        playback.identity = nil
        if retainedAnimations[animation] != nil {
            idleAnimations.insert(animation)
        }
        playback.tasks.cancelAll()
    }

    func frame(
        at index: Int,
        for playback: Playback?,
        using reader: any ImageFrameReader,
    ) async throws -> PlatformImage {
        try Task.checkCancellation()
        guard let playback else { return try await reader.frame(at: index) }
        // Copy the identifier here so a suspended request doesn't keep the source token alive.
        guard let animation = playback.identity.map(ObjectIdentifier.init) else { throw CancellationError() }

        if let frame = retainedAnimations[animation]?.frames[index] {
            recency.touch(FrameKey(animation: animation, index: index))
            return frame.image
        }

        let waiter = playback.tasks.join(index) { execution in
            Task {
                await decodeFrame(at: index, using: reader, playback: playback, execution: execution)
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
    ) async {
        let result: Result<PlatformImage, any Error>
        do {
            try Task.checkCancellation()
            result = .success(try await reader.frame(at: index))
        } catch {
            result = .failure(error)
        }

        guard playback.tasks.finish(execution, for: index, with: result),
              playback.retainsFrames,
              let identity = playback.identity,
              case let .success(frame) = result
        else { return }

        retain(frame, at: index, for: identity)
    }

    private func fitsInBudget(_ animation: ImageAnimation) -> Bool {
        var remaining = byteLimit
        for index in 0 ..< animation.frameCount {
            guard let cost = animation.estimatedDecodedByteCount(at: index), cost <= remaining else {
                return false
            }
            remaining -= cost
        }
        return true
    }

    private func retain(_ image: PlatformImage, at index: Int, for identity: ImageAnimationIdentityToken) {
        guard let cost = image.rasterByteCount, cost > 0, cost <= byteLimit else { return }

        discardExpiredAnimations()
        makeRoom(for: cost)
        let animation = ObjectIdentifier(identity)
        let retained = retainedAnimations[animation] ?? RetainedAnimation(identity: identity)
        retained.frames[index] = RetainedFrame(image: image, byteCount: cost)
        retainedAnimations[animation] = retained
        recency.touch(FrameKey(animation: animation, index: index))
        retainedByteCount += cost
    }

    private func makeRoom(for cost: Int) {
        let remaining = byteLimit - cost
        var candidate = recency.oldest
        while retainedByteCount > remaining, !idleAnimations.isEmpty, let key = candidate {
            candidate = recency.next(after: key)
            if idleAnimations.contains(key.animation) { removeFrame(for: key) }
        }
        while retainedByteCount > remaining, let oldest = recency.oldest {
            removeFrame(for: oldest)
        }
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
