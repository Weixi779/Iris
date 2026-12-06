//
//  ImageAnimationPlayer.swift
//  IrisAnimation
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import Iris

@MainActor
final class ImageAnimationPlayer {
    enum Phase: Equatable {
        case ready
        case preparingFrame0
        case playing
        case paused
        case finished
        case failed
        case stopped
    }

    private struct BufferedFrame {
        let index: Int
        let frame: PlatformImage
    }

    private final class FrameToken: Sendable {}

    private let animation: ImageAnimation
    private let frameReader: any ImageFrameReader
    private let framePool: ImageAnimationFramePool
    private let timeline: ImageAnimationTimeline
    private let prefetchByteLimit: UInt

    private var onImageChange: (@MainActor (PlatformImage) -> Void)?
    private var onRequiresTicksChange: (@MainActor (Bool) -> Void)?

    private(set) var currentImage: PlatformImage
    private(set) var currentFrameIndex: Int?
    private(set) var phase: Phase = .ready
    private(set) var requiresTicks = false

    var isPlayRequested = true {
        didSet {
            guard isPlayRequested != oldValue else { return }
            if isPlayRequested {
                if phase == .finished || phase == .failed {
                    restart()
                } else {
                    startOrResumeIfPossible()
                }
            } else {
                pausePlayback()
            }
        }
    }

    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            if isActive {
                startOrResumeIfPossible()
            } else {
                pausePlayback()
            }
        }
    }

    private var elapsed: Duration = .zero
    private var lastTickTime: Duration?
    private var latestDesiredIndex = 0
    private var pooledPlayback: ImageAnimationFramePool.Playback?

    private var frameToken = FrameToken()
    private var demandedTask: Task<Void, Never>?
    private var demandedIndex: Int?

    private var bufferedFrame: BufferedFrame?
    private var prefetchToken = FrameToken()
    private var prefetchTask: Task<Void, Never>?
    private var prefetchIndex: Int?
    private var promotedPrefetchIndex: Int?
    private var prefetchAttemptedAfterFrameIndex: Int?

    init?(
        container: ImageContainer,
        prefetchByteLimit: UInt,
        framePool: ImageAnimationFramePool = .shared,
        onImageChange: @escaping @MainActor (PlatformImage) -> Void,
        onRequiresTicksChange: @escaping @MainActor (Bool) -> Void,
    ) {
        guard let animation = container.animation else {
            return nil
        }
        self.animation = animation
        frameReader = animation.makeFrameReader()
        self.framePool = framePool
        timeline = ImageAnimationTimeline(animation: animation)
        self.prefetchByteLimit = prefetchByteLimit
        currentImage = container.image
        self.onImageChange = onImageChange
        self.onRequiresTicksChange = onRequiresTicksChange
    }

    isolated deinit {
        releaseFrameRequests()
    }

    func tick(at monotonicTime: Duration) {
        guard requiresTicks else { return }

        if let lastTickTime {
            let delta = monotonicTime - lastTickTime
            if delta > .zero {
                elapsed += delta
            }
        }
        lastTickTime = monotonicTime
        refreshTimelineDemand()
    }

    func stop() {
        guard phase != .stopped else { return }
        releaseFrameRequests()
        lastTickTime = nil
        phase = .stopped
        updateRequiresTicks()
        onImageChange = nil
        onRequiresTicksChange = nil
    }

    private func startOrResumeIfPossible() {
        guard isActive, isPlayRequested else {
            updateRequiresTicks()
            return
        }

        switch phase {
        case .ready:
            prepareFrame0()
        case .paused:
            pooledPlayback = framePool.join(animation, current: currentFrameIndex ?? 0)
            phase = .playing
            lastTickTime = nil
            updateRequiresTicks()
            refreshTimelineDemand()
        case .preparingFrame0, .playing, .finished, .failed, .stopped:
            updateRequiresTicks()
        }
    }

    private func pausePlayback() {
        switch phase {
        case .preparingFrame0:
            releaseFrameRequests()
            phase = .ready
        case .playing:
            releaseFrameRequests()
            lastTickTime = nil
            phase = .paused
        case .ready, .paused, .finished, .failed, .stopped:
            break
        }
        updateRequiresTicks()
    }

    private func restart() {
        guard phase != .stopped else { return }
        invalidateDemand()
        invalidatePrefetch()
        elapsed = .zero
        lastTickTime = nil
        currentFrameIndex = nil
        latestDesiredIndex = 0
        phase = .ready
        updateRequiresTicks()
        startOrResumeIfPossible()
    }

    private func prepareFrame0() {
        guard phase != .stopped else { return }
        invalidateDemand()
        invalidatePrefetch()
        elapsed = .zero
        lastTickTime = nil
        currentFrameIndex = nil
        latestDesiredIndex = 0
        pooledPlayback = framePool.join(animation)
        phase = .preparingFrame0
        updateRequiresTicks()
        requestDemand(at: 0)
    }

    private func refreshTimelineDemand() {
        guard phase == .playing, isActive, isPlayRequested else { return }

        let position = timeline.position(at: elapsed)
        if position.isCompleted {
            latestDesiredIndex = timeline.frameCount - 1
            if currentFrameIndex == latestDesiredIndex {
                finish()
            } else {
                requestDemand(at: latestDesiredIndex)
            }
            return
        }

        latestDesiredIndex = position.frameIndex
        if currentFrameIndex == latestDesiredIndex {
            schedulePrefetchIfPossible(at: position.nextFrameIndex)
        } else {
            requestDemand(at: latestDesiredIndex)
        }
    }

    private var hasDemandInFlight: Bool {
        demandedTask != nil || promotedPrefetchIndex != nil
    }

    private func requestDemand(at index: Int) {
        guard phase == .preparingFrame0 || phase == .playing,
              isActive,
              isPlayRequested,
              !hasDemandInFlight,
              demandedIndex != index
        else {
            return
        }

        framePool.updateWindow(for: pooledPlayback, current: currentFrameIndex ?? index, next: currentFrameIndex.map { _ in index })

        if let bufferedFrame, bufferedFrame.index == index {
            self.bufferedFrame = nil
            acceptDemandedFrame(bufferedFrame.frame, at: index)
            return
        }

        if prefetchIndex == index, prefetchTask != nil {
            promotedPrefetchIndex = index
            return
        }

        invalidatePrefetch()
        let token = frameToken
        demandedIndex = index
        demandedTask = Task { [weak self, framePool, pooledPlayback, frameReader, token] in
            do {
                let frame = try await framePool.frame(at: index, for: pooledPlayback, using: frameReader)
                guard !Task.isCancelled else { return }
                self?.completeDemand(
                    .success(frame),
                    at: index,
                    token: token,
                )
            } catch {
                guard !Task.isCancelled else { return }
                self?.completeDemand(
                    .failure(error),
                    at: index,
                    token: token,
                )
            }
        }
    }

    private func completeDemand(
        _ result: Result<PlatformImage, Error>,
        at index: Int,
        token: FrameToken,
    ) {
        guard token === frameToken,
              demandedIndex == index,
              isActive,
              isPlayRequested,
              phase == .preparingFrame0 || phase == .playing
        else {
            return
        }

        demandedTask = nil
        demandedIndex = nil
        switch result {
        case let .success(frame):
            acceptDemandedFrame(frame, at: index)
        case .failure:
            fail()
        }
    }

    private func acceptDemandedFrame(
        _ frame: PlatformImage,
        at index: Int,
    ) {
        guard isActive, isPlayRequested else { return }

        currentFrameIndex = index
        prefetchAttemptedAfterFrameIndex = nil
        currentImage = frame
        onImageChange?(frame)

        if phase == .preparingFrame0 {
            elapsed = .zero
            lastTickTime = nil
            phase = .playing
            updateRequiresTicks()
        }

        refreshTimelineDemand()
    }

    private func schedulePrefetchIfPossible(at nextFrameIndex: Int?) {
        guard phase == .playing,
              isActive,
              isPlayRequested,
              let currentFrameIndex
        else {
            return
        }

        let next = nextFrameIndex.flatMap { index in
            canPrefetch(at: index) ? index : nil
        }
        framePool.updateWindow(for: pooledPlayback, current: currentFrameIndex, next: next)

        guard let nextFrameIndex else {
            invalidateSpeculativePrefetch()
            return
        }

        guard !hasDemandInFlight,
              next != nil,
              prefetchAttemptedAfterFrameIndex != currentFrameIndex
        else {
            return
        }

        guard bufferedFrame?.index != nextFrameIndex,
              prefetchIndex != nextFrameIndex
        else {
            return
        }

        invalidatePrefetch()
        prefetchAttemptedAfterFrameIndex = currentFrameIndex
        let token = prefetchToken
        prefetchIndex = nextFrameIndex
        prefetchTask = Task { [weak self, framePool, pooledPlayback, frameReader, token] in
            do {
                let frame = try await framePool.frame(at: nextFrameIndex, for: pooledPlayback, using: frameReader)
                guard !Task.isCancelled else { return }
                self?.completePrefetch(
                    .success(frame),
                    at: nextFrameIndex,
                    token: token,
                )
            } catch {
                guard !Task.isCancelled else { return }
                self?.completePrefetch(
                    .failure(error),
                    at: nextFrameIndex,
                    token: token,
                )
            }
        }
    }

    private func canPrefetch(at index: Int) -> Bool {
        guard prefetchByteLimit > 0,
              let byteCount = animation.estimatedDecodedByteCount(at: index),
              let unsignedByteCount = UInt(exactly: byteCount)
        else { return false }

        return unsignedByteCount <= prefetchByteLimit
    }

    private func invalidateSpeculativePrefetch() {
        guard promotedPrefetchIndex == nil,
              prefetchTask != nil || prefetchIndex != nil || bufferedFrame != nil
        else {
            return
        }
        invalidatePrefetch()
    }

    private func completePrefetch(
        _ result: Result<PlatformImage, Error>,
        at index: Int,
        token: FrameToken,
    ) {
        guard token === prefetchToken, prefetchIndex == index else {
            return
        }

        prefetchTask = nil
        prefetchIndex = nil
        let wasPromoted = promotedPrefetchIndex == index
        promotedPrefetchIndex = nil

        switch result {
        case let .success(frame):
            if wasPromoted {
                guard isActive,
                      isPlayRequested,
                      phase == .playing
                else {
                    return
                }
                acceptDemandedFrame(frame, at: index)
            } else if phase == .playing, isActive, isPlayRequested {
                bufferedFrame = BufferedFrame(index: index, frame: frame)
            }
        case .failure:
            if wasPromoted,
               phase == .playing,
               isActive,
               isPlayRequested
            {
                fail()
            }
        }
    }

    private func finish() {
        guard phase == .playing else { return }
        releaseFrameRequests()
        lastTickTime = nil
        phase = .finished
        updateRequiresTicks()
    }

    private func fail() {
        guard phase != .stopped else { return }
        releaseFrameRequests()
        lastTickTime = nil
        phase = .failed
        updateRequiresTicks()
    }

    private func releaseFrameRequests() {
        invalidateDemand()
        invalidatePrefetch()
        guard let pooledPlayback else { return }
        self.pooledPlayback = nil
        framePool.leave(pooledPlayback)
    }

    private func invalidateDemand() {
        frameToken = FrameToken()
        demandedTask?.cancel()
        demandedTask = nil
        demandedIndex = nil
    }

    private func invalidatePrefetch() {
        prefetchToken = FrameToken()
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetchIndex = nil
        promotedPrefetchIndex = nil
        bufferedFrame = nil
        prefetchAttemptedAfterFrameIndex = nil
    }

    private func updateRequiresTicks() {
        let newValue = phase == .playing && isActive && isPlayRequested
        guard newValue != requiresTicks else { return }
        requiresTicks = newValue
        onRequiresTicksChange?(newValue)
    }
}
