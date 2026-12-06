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
    @Test("Another player can use a promoted prefetch after the initiating player leaves")
    func sharesPromotedPrefetch() async throws {
        let poster = try TestImageFactory.platformImage()
        let firstFrame = try TestImageFactory.platformImage(width: 2)
        let nextFrame = try TestImageFactory.platformImage(width: 3)
        let firstFrameBytes = try #require(firstFrame.rasterByteCount)
        let nextFrameBytes = try #require(nextFrame.rasterByteCount)
        let firstReader = ControlledPlayerFrameReader()
        let secondReader = ControlledPlayerFrameReader()
        let readers = FrameReaderSequence([firstReader, secondReader])
        let pool = poolSignalingWaiter(3)
        let animation = try sharedAnimation(estimatedFrameBytes: 16, makeReader: readers.next)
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
        #expect(pool.pool.retainedByteCount == firstFrameBytes + nextFrameBytes)

        second.player.stop()
        #expect(pool.pool.retainedByteCount == 0)
        #expect(second.player.currentImage === nextFrame)
    }

    @Test("The last waiter cancels its decode and a later playback uses a fresh task")
    func cancelsLastWaiterAndDiscardsLateFrame() async throws {
        let poster = try TestImageFactory.platformImage()
        let staleFrame = try TestImageFactory.platformImage(width: 2)
        let freshFrame = try TestImageFactory.platformImage(width: 3)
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
        #expect(pool.pool.retainedByteCount == 0)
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

    @Test("The frame budget evicts the least recently used frame across active animations")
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

    @Test("An oversized animation or bitmap is delivered without retaining its frames")
    func deliversFramesOutsideTheBudget() async throws {
        let image = try TestImageFactory.platformImage(width: 2)
        let cost = try #require(image.rasterByteCount)
        let reader = ImmediateFrameReader(images: [image, image])
        let oversizedAnimation = try sharedAnimation(estimatedFrameBytes: cost) { reader }
        let underestimatedAnimation = try sharedAnimation(estimatedFrameBytes: 1) { reader }

        for (animation, limit) in [(oversizedAnimation, cost), (underestimatedAnimation, cost - 1)] {
            let pool = ImageAnimationFramePool(byteLimit: limit)
            let playback = try #require(pool.join(animation))
            let frame = try await pool.frame(at: 0, for: playback, using: reader)
            #expect(frame === image)
            #expect(pool.retainedByteCount == 0)
            pool.leave(playback)
        }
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
    makeReader: @escaping @Sendable () -> any ImageFrameReader,
) throws -> ImageAnimation {
    var animation = try ImageAnimation(
        frameDurations: [.seconds(1), .seconds(1)],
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
