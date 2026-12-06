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
        fileprivate let animation: ObjectIdentifier
        fileprivate let retainsFrames: Bool
        fileprivate var playerCount = 1

        fileprivate init(animation: ObjectIdentifier, retainsFrames: Bool) {
            self.animation = animation
            self.retainsFrames = retainsFrames
        }
    }

    private struct FrameKey: Hashable {
        let playback: ObjectIdentifier
        let index: Int
    }

    private struct RetainedFrame {
        let image: PlatformImage
        let byteCount: Int
    }

    private let byteLimit: Int
    private let onWaiterRegistered: (() -> Void)?
    private let tasks = InFlightTasks<FrameKey, PlatformImage>()
    private var playbacks: [ObjectIdentifier: Playback] = [:]
    private var frames: [FrameKey: RetainedFrame] = [:]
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
        let identity = animation.instanceIdentity
        if let playback = playbacks[identity] {
            playback.playerCount += 1
            return playback
        }

        let playback = Playback(animation: identity, retainsFrames: fitsInBudget(animation))
        playbacks[identity] = playback
        return playback
    }

    func leave(_ playback: Playback) {
        playback.playerCount -= 1
        guard playback.playerCount == 0 else { return }

        playbacks.removeValue(forKey: playback.animation)
        let identity = ObjectIdentifier(playback)
        for key in frames.keys where key.playback == identity {
            removeFrame(for: key)
        }
    }

    func frame(
        at index: Int,
        for playback: Playback?,
        using reader: any ImageFrameReader,
    ) async throws -> PlatformImage {
        try Task.checkCancellation()
        guard let playback else { return try await reader.frame(at: index) }
        guard playback.playerCount > 0 else { throw CancellationError() }

        let key = FrameKey(playback: ObjectIdentifier(playback), index: index)
        if let frame = frames[key] {
            recency.touch(key)
            return frame.image
        }

        let waiter = tasks.join(key) { execution in
            Task {
                await decodeFrame(for: key, using: reader, playback: playback, execution: execution)
            }
        }
        defer { tasks.leave(waiter, for: key) }
        onWaiterRegistered?()
        return try await waiter.value(isolation: MainActor.shared)
    }

    private func decodeFrame(
        for key: FrameKey,
        using reader: any ImageFrameReader,
        playback: Playback,
        execution: InFlightTasks<FrameKey, PlatformImage>.Execution,
    ) async {
        let result: Result<PlatformImage, any Error>
        do {
            try Task.checkCancellation()
            result = .success(try await reader.frame(at: key.index))
        } catch {
            result = .failure(error)
        }

        guard tasks.finish(execution, for: key, with: result),
              playback.playerCount > 0,
              playback.retainsFrames,
              case let .success(frame) = result
        else { return }

        retain(frame, for: key)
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

    private func retain(_ image: PlatformImage, for key: FrameKey) {
        guard let cost = image.rasterByteCount, cost > 0, cost <= byteLimit else { return }

        while retainedByteCount > byteLimit - cost, let oldest = recency.oldest {
            removeFrame(for: oldest)
        }
        frames[key] = RetainedFrame(image: image, byteCount: cost)
        recency.touch(key)
        retainedByteCount += cost
    }

    private func removeFrame(for key: FrameKey) {
        guard let frame = frames.removeValue(forKey: key) else { return }
        recency.remove(key)
        retainedByteCount -= frame.byteCount
    }
}
