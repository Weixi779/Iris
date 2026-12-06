//
//  ImageAnimationFramePoolTests.swift
//  IrisAnimationTests
//
//  Created by weixi on 2026/12/6.
//  Copyright © 2026 Iris. All rights reserved.
//

@testable import Iris
@testable import IrisAnimation
import IrisTestSupport
import Synchronization
import Testing

@Suite("Image animation frame pool", .timeLimit(.minutes(1)))
@MainActor
struct ImageAnimationFramePoolTests {
    @Test("Another player can use a promoted prefetch after the initiating player leaves", arguments: [true, false])
    func sharesPromotedPrefetch(retainsWholeAnimation: Bool) async throws {
        let poster = try TestImageFactory.platformImage()
        let firstFrame = try TestImageFactory.platformImage(width: 2)
        let nextFrame = try TestImageFactory.platformImage(width: 3)
        let firstFrameBytes = try #require(firstFrame.rasterByteCount)
        let nextFrameBytes = try #require(nextFrame.rasterByteCount)
        let firstReader = ControlledPlayerFrameReader()
        let secondReader = ControlledPlayerFrameReader()
        let readers = FrameReaderSequence([firstReader, secondReader])
        let pool = poolSignalingWaiter(3, byteLimit: retainsWholeAnimation ? 1024 : firstFrameBytes + nextFrameBytes)
        let animation = try sharedAnimation(
            estimatedFrameBytes: 16,
            frameCount: retainsWholeAnimation ? 2 : 3,
            makeReader: readers.next,
        )
        let container = ImageContainer(image: poster, animation: animation)
        let first = try makePlayer(container, pool: pool.pool, prefetchByteLimit: 16)
        let second = try makePlayer(container, pool: pool.pool, prefetchByteLimit: 0)

        first.player.isActive = true
        await firstReader.waitForCallCount(1)
        await firstReader.succeedNext(at: 0, with: firstFrame)
        await first.recorder.waitForImageCount(1)
        await firstReader.waitForCallCount(2)
        first.player.tick(at: .zero)
        first.player.tick(at: .seconds(1))

        second.player.isActive = true
        await second.recorder.waitForImageCount(1)
        #expect(second.player.currentImage === firstFrame)
        second.player.tick(at: .zero)
        second.player.tick(at: .seconds(1))
        await pool.waiterJoined.wait()

        first.player.stop()
        await firstReader.succeedNext(at: 1, with: nextFrame)
        await second.recorder.waitForImageCount(2)

        #expect(first.player.currentImage === firstFrame)
        #expect(second.player.currentImage === nextFrame)
        #expect(await firstReader.requestedIndices == [0, 1])
        #expect(await firstReader.cancelledIndices.isEmpty)
        #expect(await secondReader.requestedIndices.isEmpty)
        let expectedBytes = retainsWholeAnimation ? firstFrameBytes + nextFrameBytes : nextFrameBytes
        #expect(pool.pool.retainedByteCount == expectedBytes)

        second.player.stop()
        #expect(pool.pool.retainedByteCount == expectedBytes)
        #expect(second.player.currentImage === nextFrame)
    }

    @Test("The last waiter cancels its decode and a later playback uses a fresh task")
    func cancelsLastWaiterAndDiscardsLateFrame() async throws {
        let poster = try TestImageFactory.platformImage()
        let staleFrame = try TestImageFactory.platformImage(width: 2)
        let freshFrame = try TestImageFactory.platformImage(width: 3)
        let freshBytes = try #require(freshFrame.rasterByteCount)
        let firstReader = ControlledPlayerFrameReader()
        let secondReader = ControlledPlayerFrameReader()
        let readers = FrameReaderSequence([firstReader, secondReader])
        let pool = poolSignalingWaiter(2)
        let animation = try sharedAnimation(estimatedFrameBytes: 16, makeReader: readers.next)
        let container = ImageContainer(image: poster, animation: animation)
        let first = try makePlayer(container, pool: pool.pool, prefetchByteLimit: 0)
        let second = try makePlayer(container, pool: pool.pool, prefetchByteLimit: 0)

        first.player.isActive = true
        await firstReader.waitForCallCount(1)
        second.player.isActive = true
        await pool.waiterJoined.wait()

        first.player.isActive = false
        second.player.stop()
        await firstReader.waitForCancellationCount(1)
        #expect(await firstReader.cancelledIndices == [0])
        #expect(await secondReader.requestedIndices.isEmpty)
        #expect(pool.pool.retainedByteCount == 0)

        first.player.isActive = true
        await firstReader.waitForCallCount(2)
        await firstReader.succeedNext(at: 0, with: staleFrame)
        await firstReader.waitForCompletedCallCount(1)
        await firstReader.succeedNext(at: 0, with: freshFrame)
        await first.recorder.waitForImageCount(1)

        #expect(first.player.currentImage === freshFrame)
        #expect(first.recorder.images.allSatisfy { $0 !== staleFrame })
        #expect(second.recorder.images.isEmpty)
        first.player.stop()
        #expect(pool.pool.retainedByteCount == freshBytes)
    }

    @Test("A new demand replaces a cancelled last wait on the same active playback")
    func replacesCancelledWaitWithoutLeavingPlayback() async throws {
        let staleFrame = try TestImageFactory.platformImage(width: 2)
        let freshFrame = try TestImageFactory.platformImage(width: 3)
        let firstReader = ControlledPlayerFrameReader()
        let replacementReader = ImmediateFrameReader(images: [freshFrame])
        let pool = ImageAnimationFramePool()
        let animation = try sharedAnimation(estimatedFrameBytes: 16) { firstReader }
        let playback = try #require(pool.join(animation))
        defer { pool.leave(playback) }

        let previous = Task {
            try await pool.frame(at: 0, for: playback, using: firstReader)
        }
        await firstReader.waitForCallCount(1)
        let completePrevious = Task {
            await firstReader.succeedNext(at: 0, with: staleFrame)
        }

        previous.cancel()
        let frame = try await pool.frame(at: 0, for: playback, using: replacementReader)
        await completePrevious.value

        #expect(frame === freshFrame)
        #expect(await replacementReader.requestedIndices == [0])
        await #expect(throws: CancellationError.self) { _ = try await previous.value }
    }

    @Test("The frame budget reserves active windows before additional frames")
    func retainsFramesUnderOneBudget() async throws {
        let images = try (0..<2).map { _ in try TestImageFactory.platformImage(width: 2) }
        let cost = try #require(images[0].rasterByteCount)
        let memory = try ImageMemoryConfiguration(total: .bytes(3 * cost), animationFrames: .bytes(2 * cost))
        let pool = ImageAnimationFramePool(memoryConfiguration: memory)
        let firstReader = ImmediateFrameReader(images: images)
        let secondImages = try (0..<2).map { _ in try TestImageFactory.platformImage(width: 2) }
        let secondReader = ImmediateFrameReader(images: secondImages)
        let first = try sharedAnimation(estimatedFrameBytes: cost) { firstReader }
        let second = try sharedAnimation(estimatedFrameBytes: cost) { secondReader }
        let firstPlayback = try #require(pool.join(first))
        let secondPlayback = try #require(pool.join(second))

        _ = try await pool.frame(at: 0, for: firstPlayback, using: firstReader)
        _ = try await pool.frame(at: 1, for: firstPlayback, using: firstReader)
        _ = try await pool.frame(at: 0, for: firstPlayback, using: firstReader)
        _ = try await pool.frame(at: 0, for: secondPlayback, using: secondReader)
        #expect(pool.retainedByteCount == 2 * cost)

        _ = try await pool.frame(at: 0, for: firstPlayback, using: firstReader)
        #expect(await firstReader.requestedIndices == [0, 1])
        _ = try await pool.frame(at: 1, for: firstPlayback, using: firstReader)
        #expect(await firstReader.requestedIndices == [0, 1, 1])
        #expect(pool.retainedByteCount == 2 * cost)

        pool.leave(firstPlayback)
        pool.leave(secondPlayback)
        #expect(pool.retainedByteCount == 2 * cost)
    }

    @Test("Leaving cancels the old generation and returning reuses only completed frames")
    func reusesCompletedFramesAfterLeaving() async throws {
        let frame0 = try TestImageFactory.platformImage(width: 2)
        let frame1 = try TestImageFactory.platformImage(width: 2)
        let stale = try TestImageFactory.platformImage(width: 3)
        let cost = try #require(frame0.rasterByteCount)
        let firstReader = ImmediateFrameReader(images: [frame0, stale])
        let pendingReader = ControlledPlayerFrameReader()
        let returningReader = ControlledPlayerFrameReader()
        let unexpectedReader = ImmediateFrameReader(images: [stale, stale])
        let animation = try sharedAnimation(estimatedFrameBytes: cost) { firstReader }
        let pool = ImageAnimationFramePool(byteLimit: 2 * cost)
        let first = try #require(pool.join(animation))
        _ = try await pool.frame(at: 0, for: first, using: firstReader)
        let pending = Task { try await pool.frame(at: 1, for: first, using: pendingReader) }
        await pendingReader.waitForCallCount(1)

        pool.leave(first)
        await pendingReader.waitForCancellationCount(1)
        await #expect(throws: CancellationError.self) { _ = try await pending.value }
        #expect(pool.retainedByteCount == cost)

        let returning = try #require(pool.join(animation))
        defer { pool.leave(returning) }
        #expect(returning !== first)
        #expect(try await pool.frame(at: 0, for: returning, using: unexpectedReader) === frame0)
        let newRequest = Task { try await pool.frame(at: 1, for: returning, using: returningReader) }
        await returningReader.waitForCallCount(1)
        await pendingReader.succeedNext(at: 1, with: stale)
        await pendingReader.waitForCompletedCallCount(1)
        await returningReader.succeedNext(at: 1, with: frame1)
        #expect(try await newRequest.value === frame1)
        #expect(try await pool.frame(at: 1, for: returning, using: unexpectedReader) === frame1)
        #expect(await returningReader.requestedIndices == [1])
        #expect(await unexpectedReader.requestedIndices.isEmpty)
        #expect(pool.retainedByteCount == 2 * cost)
    }

    @Test("The least recently used idle frame is evicted before an older active frame")
    func evictsIdleFramesFirst() async throws {
        let frame0 = try TestImageFactory.platformImage(width: 2)
        let frame1 = try TestImageFactory.platformImage(width: 2)
        let cost = try #require(frame0.rasterByteCount)
        let activeReader = ImmediateFrameReader(images: [frame0, frame1])
        let idleReader = ImmediateFrameReader(images: [frame0, frame1])
        let newcomerReader = ImmediateFrameReader(images: [frame0, frame1])
        let activeAnimation = try sharedAnimation(estimatedFrameBytes: cost) { activeReader }
        let idleAnimation = try sharedAnimation(estimatedFrameBytes: cost) { idleReader }
        let newcomerAnimation = try sharedAnimation(estimatedFrameBytes: cost) { newcomerReader }
        let pool = ImageAnimationFramePool(byteLimit: 4 * cost)
        let active = try #require(pool.join(activeAnimation))
        defer { pool.leave(active) }
        let idle = try #require(pool.join(idleAnimation))

        _ = try await pool.frame(at: 0, for: active, using: activeReader)
        _ = try await pool.frame(at: 0, for: idle, using: idleReader)
        _ = try await pool.frame(at: 1, for: idle, using: idleReader)
        pool.leave(idle)

        let newcomer = try #require(pool.join(newcomerAnimation))
        defer { pool.leave(newcomer) }
        _ = try await pool.frame(at: 0, for: newcomer, using: newcomerReader)
        _ = try await pool.frame(at: 1, for: newcomer, using: newcomerReader)
        #expect(pool.retainedByteCount == 4 * cost)

        _ = try await pool.frame(at: 0, for: active, using: activeReader)
        #expect(await activeReader.requestedIndices == [0])
        let returning = try #require(pool.join(idleAnimation, current: 1))
        defer { pool.leave(returning) }
        _ = try await pool.frame(at: 1, for: returning, using: idleReader)
        #expect(await idleReader.requestedIndices == [0, 1])
        pool.updateWindow(for: returning, current: 0, next: nil)
        _ = try await pool.frame(at: 0, for: returning, using: idleReader)
        #expect(await idleReader.requestedIndices == [0, 1, 0])
    }

    @Test("One admission can evict several idle frames under the default 8 MiB cap")
    func evictsMultipleIdleFrames() async throws {
        let frame = try TestImageFactory.platformImage(width: 1024, height: 256)
        let large = try TestImageFactory.platformImage(width: 1024, height: 1024)
        let mib = 1024 * 1024
        try #require(frame.rasterByteCount == mib)
        try #require(large.rasterByteCount == 4 * mib)
        let activeReader = ImmediateFrameReader(images: [frame, frame])
        let idleReader = ImmediateFrameReader(images: [frame, frame])
        let recentReader = ImmediateFrameReader(images: [frame, frame])
        let newcomerReader = ImmediateFrameReader(images: [frame, large])
        let activeAnimation = try sharedAnimation(estimatedFrameBytes: mib) { activeReader }
        let idleAnimation = try sharedAnimation(estimatedFrameBytes: mib) { idleReader }
        let recentAnimation = try sharedAnimation(estimatedFrameBytes: mib) { recentReader }
        var newcomerAnimation = try ImageAnimation(
            frameDurations: [.seconds(1), .seconds(1)],
            repetition: .infinite,
            estimatedDecodedByteCount: { $0 == 0 ? mib : 4 * mib },
        ) { newcomerReader }
        newcomerAnimation.sharesDecodedFrames = true
        let pool = ImageAnimationFramePool()

        let active = try #require(pool.join(activeAnimation, next: 1))
        let idle = try #require(pool.join(idleAnimation))
        let recent = try #require(pool.join(recentAnimation))
        _ = try await pool.frame(at: 0, for: active, using: activeReader)
        _ = try await pool.frame(at: 1, for: active, using: activeReader)
        _ = try await pool.frame(at: 0, for: idle, using: idleReader)
        _ = try await pool.frame(at: 1, for: idle, using: idleReader)
        _ = try await pool.frame(at: 0, for: recent, using: recentReader)
        pool.leave(idle)
        pool.leave(recent)
        let newcomer = try #require(pool.join(newcomerAnimation, next: 1))
        _ = try await pool.frame(at: 0, for: newcomer, using: newcomerReader)
        #expect(pool.retainedByteCount == 6 * mib)

        _ = try await pool.frame(at: 1, for: newcomer, using: newcomerReader)
        #expect(pool.retainedByteCount == 8 * mib)
        _ = try await pool.frame(at: 0, for: active, using: activeReader)
        #expect(await activeReader.requestedIndices == [0, 1])
        let returningRecent = try #require(pool.join(recentAnimation))
        _ = try await pool.frame(at: 0, for: returningRecent, using: recentReader)
        #expect(await recentReader.requestedIndices == [0])
        let returningIdle = try #require(pool.join(idleAnimation))
        _ = try await pool.frame(at: 0, for: returningIdle, using: idleReader)
        pool.updateWindow(for: returningIdle, current: 1, next: nil)
        _ = try await pool.frame(at: 1, for: returningIdle, using: idleReader)
        #expect(await idleReader.requestedIndices == [0, 1, 0, 1])
        #expect(pool.retainedByteCount <= 8 * mib)
    }

    @Test("Idle frames release when the source identity expires and the pool is used again")
    func discardsIdleFramesForReleasedAnimation() async throws {
        let frame = try TestImageFactory.platformImage(width: 2)
        let cost = try #require(frame.rasterByteCount)
        let reader = ImmediateFrameReader(images: [frame, frame])
        var animation: ImageAnimation? = try sharedAnimation(estimatedFrameBytes: cost) { reader }
        weak let identity = animation?.identityToken
        let pool = ImageAnimationFramePool(byteLimit: 2 * cost)
        let first = try #require(animation.flatMap { pool.join($0) })
        _ = try await pool.frame(at: 0, for: first, using: reader)
        pool.leave(first)
        #expect(pool.retainedByteCount == cost)

        animation = nil
        #expect(identity == nil)
        let replacement = try sharedAnimation(estimatedFrameBytes: cost) { reader }
        let second = try #require(pool.join(replacement))
        defer { pool.leave(second) }
        #expect(pool.retainedByteCount == 0)
    }

    @Test("Zero frame budget coalesces an active decode without retaining the result")
    func coalescesWithoutRetaining() async throws {
        let image = try TestImageFactory.platformImage(width: 2)
        let cost = try #require(image.rasterByteCount)
        let firstReader = ControlledPlayerFrameReader()
        let secondReader = ImmediateFrameReader(images: [image])
        let memory = try ImageMemoryConfiguration(animationFrames: .bytes(0))
        let (pool, waiterJoined) = poolSignalingWaiter(2, byteLimit: memory.animationFrameByteLimit)
        let animation = try sharedAnimation(estimatedFrameBytes: cost) { firstReader }
        let playback = try #require(pool.join(animation))
        defer { pool.leave(playback) }

        let first = Task { try await pool.frame(at: 0, for: playback, using: firstReader) }
        await firstReader.waitForCallCount(1)
        let second = Task { try await pool.frame(at: 0, for: playback, using: secondReader) }
        await waiterJoined.wait()
        await firstReader.succeedNext(at: 0, with: image)

        #expect(try await first.value === image)
        #expect(try await second.value === image)
        #expect(await secondReader.requestedIndices.isEmpty)
        #expect(pool.retainedByteCount == 0)

        _ = try await pool.frame(at: 0, for: playback, using: secondReader)
        #expect(await secondReader.requestedIndices == [0])
        #expect(pool.retainedByteCount == 0)
    }

    @Test("An oversized bitmap is delivered without retaining it")
    func deliversBitmapOutsideTheBudget() async throws {
        let image = try TestImageFactory.platformImage(width: 4)
        let smallFrame = try TestImageFactory.platformImage(width: 1)
        let cost = try #require(smallFrame.rasterByteCount)
        try #require(image.rasterByteCount == 4 * cost)
        let reader = ImmediateFrameReader(images: [image, image])
        let underestimatedAnimation = try sharedAnimation(estimatedFrameBytes: 1) { reader }
        let pool = ImageAnimationFramePool(byteLimit: 2 * cost)
        let playback = try #require(pool.join(underestimatedAnimation))
        defer { pool.leave(playback) }

        let frame = try await pool.frame(at: 0, for: playback, using: reader)
        #expect(frame === image)
        #expect(pool.retainedByteCount == 0)

        let smallReader = ImmediateFrameReader(images: [smallFrame, smallFrame])
        let small = try sharedAnimation(estimatedFrameBytes: cost) { smallReader }
        let smallPlayback = try #require(pool.join(small))
        defer { pool.leave(smallPlayback) }
        _ = try await pool.frame(at: 0, for: smallPlayback, using: smallReader)
        _ = try await pool.frame(at: 1, for: smallPlayback, using: smallReader)
        #expect(pool.retainedByteCount == 2 * cost)
    }

    @Test("Staggered players share the union of their two-frame windows")
    func sharesOverlappingWindows() async throws {
        let images = try (0 ..< 5).map { _ in try TestImageFactory.platformImage(width: 2) }
        let cost = try #require(images[0].rasterByteCount)
        let firstReader = ImmediateFrameReader(images: images)
        let secondReader = ImmediateFrameReader(images: images)
        let animation = try sharedAnimation(estimatedFrameBytes: cost, frameCount: images.count) { firstReader }
        let pool = ImageAnimationFramePool(byteLimit: 3 * cost)
        let first = try #require(pool.join(animation, current: 0, next: 1))
        let second = try #require(pool.join(animation, current: 1, next: 2))
        defer {
            pool.leave(first)
            pool.leave(second)
        }

        _ = try await pool.frame(at: 0, for: first, using: firstReader)
        _ = try await pool.frame(at: 1, for: first, using: firstReader)
        _ = try await pool.frame(at: 1, for: second, using: secondReader)
        _ = try await pool.frame(at: 2, for: second, using: secondReader)
        #expect(pool.retainedByteCount == 3 * cost)
        #expect(await secondReader.requestedIndices == [2])

        pool.updateWindow(for: first, current: 2, next: 3)
        #expect(pool.retainedByteCount == 2 * cost)
        _ = try await pool.frame(at: 3, for: first, using: firstReader)
        _ = try await pool.frame(at: 1, for: second, using: secondReader)
        #expect(await secondReader.requestedIndices == [2])
        #expect(pool.retainedByteCount == 3 * cost)

        _ = try await pool.frame(at: 0, for: first, using: firstReader)
        _ = try await pool.frame(at: 0, for: first, using: firstReader)
        #expect(await firstReader.requestedIndices == [0, 1, 3, 0, 0])
        #expect(pool.retainedByteCount == 3 * cost)
    }

    @Test("The smallest animation keeps its whole cache after reserving both active windows")
    func prefersSmallWholeAnimation() async throws {
        let image = try TestImageFactory.platformImage(width: 2)
        let cost = try #require(image.rasterByteCount)
        let largeReader = ImmediateFrameReader(images: Array(repeating: image, count: 5))
        let smallReader = ImmediateFrameReader(images: Array(repeating: image, count: 3))
        let large = try sharedAnimation(estimatedFrameBytes: cost, frameCount: 5) { largeReader }
        let small = try sharedAnimation(estimatedFrameBytes: cost, frameCount: 3) { smallReader }
        let pool = ImageAnimationFramePool(byteLimit: 6 * cost)
        let largePlayback = try #require(pool.join(large, next: 1))
        defer { pool.leave(largePlayback) }
        for index in 0 ..< 5 {
            _ = try await pool.frame(at: index, for: largePlayback, using: largeReader)
        }
        #expect(pool.retainedByteCount == 5 * cost)

        let smallPlayback = try #require(pool.join(small, next: 1))
        defer { pool.leave(smallPlayback) }
        #expect(pool.retainedByteCount == 2 * cost)
        for index in [0, 1, 2, 0, 1, 2] {
            _ = try await pool.frame(at: index, for: smallPlayback, using: smallReader)
        }
        #expect(await smallReader.requestedIndices == [0, 1, 2])
        _ = try await pool.frame(at: 0, for: largePlayback, using: largeReader)
        _ = try await pool.frame(at: 2, for: largePlayback, using: largeReader)
        #expect(await largeReader.requestedIndices == [0, 1, 2, 3, 4, 2])
        #expect(pool.retainedByteCount == 5 * cost)
    }

    @Test("Actual window costs protect a smaller whole animation under the 8 MiB budget", arguments: [false, true])
    func actualWindowCostsProtectSmallWholeAnimation(rejoins: Bool) async throws {
        let mib = 1024 * 1024
        let smallFrame = try TestImageFactory.platformImage(width: 1024, height: 256)
        let firstLargeFrame = try TestImageFactory.platformImage(width: 1024, height: 1024)
        let nextLargeFrame = try TestImageFactory.platformImage(width: 1024, height: 512)
        try #require(smallFrame.rasterByteCount == mib)
        try #require(firstLargeFrame.rasterByteCount == 4 * mib)
        try #require(nextLargeFrame.rasterByteCount == 2 * mib)
        let largeReader = ImmediateFrameReader(images: [firstLargeFrame, nextLargeFrame, smallFrame, smallFrame])
        let smallReader = ImmediateFrameReader(images: [smallFrame, smallFrame])
        let large = try sharedAnimation(estimatedFrameBytes: mib, frameCount: 4) { largeReader }
        let small = try sharedAnimation(estimatedFrameBytes: mib) { smallReader }
        let pool = ImageAnimationFramePool()
        var largePlayback = try #require(pool.join(large, next: 1))
        let smallPlayback = try #require(pool.join(small))
        defer {
            pool.leave(largePlayback)
            pool.leave(smallPlayback)
        }

        for index in 0 ..< 2 {
            _ = try await pool.frame(at: index, for: largePlayback, using: largeReader)
            _ = try await pool.frame(at: index, for: smallPlayback, using: smallReader)
        }
        #expect(pool.retainedByteCount == 8 * mib)

        if rejoins {
            pool.leave(largePlayback)
            largePlayback = try #require(pool.join(large, next: 1))
        }

        // A frame outside the large window cannot consume the smaller animation's whole share.
        _ = try await pool.frame(at: 2, for: largePlayback, using: largeReader)
        _ = try await pool.frame(at: 2, for: largePlayback, using: largeReader)
        _ = try await pool.frame(at: 1, for: smallPlayback, using: smallReader)
        #expect(await largeReader.requestedIndices == [0, 1, 2, 2])
        #expect(await smallReader.requestedIndices == [0, 1])
        #expect(pool.retainedByteCount == 8 * mib)
    }

    @Test("A player with a shared pool prefetches only the next frame before its clock advances")
    func prefetchesOnlyNextFrame() async throws {
        let images = try (1 ... 3).map { try TestImageFactory.platformImage(width: $0) }
        let reader = ControlledPlayerFrameReader()
        let animation = try sharedAnimation(estimatedFrameBytes: 16, frameCount: images.count) { reader }
        let container = ImageContainer(image: images[2], animation: animation)
        let pool = ImageAnimationFramePool(byteLimit: 32)
        let playback = try makePlayer(container, pool: pool, prefetchByteLimit: 16)
        playback.player.isActive = true
        await reader.waitForCallCount(1)
        await reader.succeedNext(at: 0, with: images[0])
        await playback.recorder.waitForImageCount(1)
        await reader.waitForCallCount(2)
        await reader.succeedNext(at: 1, with: images[1])
        await reader.waitForCompletedCallCount(2)
        #expect(playback.player.currentFrameIndex == 0)
        #expect(await reader.requestedIndices == [0, 1])

        playback.player.tick(at: .zero)
        playback.player.tick(at: .seconds(1))
        await playback.recorder.waitForImageCount(2)
        await reader.waitForCallCount(3)
        #expect(playback.player.currentFrameIndex == 1)
        #expect(await reader.requestedIndices == [0, 1, 2])
        playback.player.stop()
        await reader.succeedNext(at: 2, with: images[2])
    }

    private func makePlayer(
        _ container: ImageContainer,
        pool: ImageAnimationFramePool,
        prefetchByteLimit: UInt,
    ) throws -> (player: ImageAnimationPlayer, recorder: PlayerImageRecorder) {
        let recorder = PlayerImageRecorder()
        let player = ImageAnimationPlayer(
            container: container,
            prefetchByteLimit: prefetchByteLimit,
            framePool: pool,
            onImageChange: { recorder.record($0) },
            onRequiresTicksChange: { _ in },
        )
        return (try #require(player), recorder)
    }

    private func poolSignalingWaiter(
        _ count: Int,
        byteLimit: Int = 1024,
    ) -> (pool: ImageAnimationFramePool, waiterJoined: TestGate) {
        let waiterJoined = TestGate()
        var registrations = 0
        let pool = ImageAnimationFramePool(byteLimit: byteLimit) {
            registrations += 1
            if registrations == count {
                Task { await waiterJoined.open() }
            }
        }
        return (pool, waiterJoined)
    }
}

private func sharedAnimation(
    estimatedFrameBytes: Int,
    frameCount: Int = 2,
    makeReader: @escaping @Sendable () -> any ImageFrameReader,
) throws -> ImageAnimation {
    var animation = try ImageAnimation(
        frameDurations: Array(repeating: .seconds(1), count: frameCount),
        repetition: .infinite,
        estimatedDecodedByteCount: { _ in estimatedFrameBytes },
        makeFrameReader: makeReader,
    )
    animation.sharesDecodedFrames = true
    return animation
}

private final class FrameReaderSequence: Sendable {
    private let readers: Mutex<ArraySlice<any ImageFrameReader>>

    init(_ readers: [any ImageFrameReader]) {
        self.readers = Mutex(readers[...])
    }

    func next() -> any ImageFrameReader {
        readers.withLock { $0.removeFirst() }
    }
}

private actor ImmediateFrameReader: ImageFrameReader {
    let images: [PlatformImage]
    private(set) var requestedIndices: [Int] = []

    init(images: [PlatformImage]) {
        self.images = images
    }

    func frame(at index: Int) -> PlatformImage {
        requestedIndices.append(index)
        return images[index]
    }
}
