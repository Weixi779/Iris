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
    @Test("Background reclamation clears active and idle frames without interrupting decode delivery")
    func backgroundClearsFramesAndRejectsInFlightFill() async throws {
        let frame = try TestImageFactory.platformImage(width: 2)
        let cost = try #require(frame.rasterByteCount)
        let configuration = try ImageMemoryConfiguration(total: .bytes(4 * cost), animationFrames: .bytes(4 * cost))
        let budget = ImageMemoryBudget(configuration: configuration, isInBackground: false)
        let pool = ImageAnimationFramePool(memory: budget)
        let immediateReader = ImmediateFrameReader(images: [frame, frame])
        let idleAnimation = try sharedAnimation(estimatedFrameBytes: cost) { immediateReader }
        let idle = try #require(pool.join(idleAnimation))
        _ = try await pool.frame(at: 0, for: idle, using: immediateReader)
        pool.leave(idle)

        let animation = try sharedAnimation(estimatedFrameBytes: cost) { immediateReader }
        let active = try #require(pool.join(animation))
        defer { pool.leave(active) }
        _ = try await pool.frame(at: 0, for: active, using: immediateReader)
        #expect(pool.retainedByteCount == 2 * cost)

        let reader = ControlledPlayerFrameReader()
        let pending = Task { try await pool.frame(at: 1, for: active, using: reader) }
        await reader.waitForCallCount(1)
        budget.handle(.didEnterBackground)
        #expect(pool.retainedByteCount == 0)
        let background = Task { try await pool.frame(at: 0, for: active, using: reader) }
        await reader.waitForCallCount(2)

        budget.handle(.willEnterForeground)
        await reader.succeedNext(at: 1, with: frame)
        await reader.succeedNext(at: 0, with: frame)
        #expect(try await pending.value === frame)
        #expect(try await background.value === frame)
        #expect(pool.retainedByteCount == 0)
        #expect(await reader.cancelledIndices.isEmpty)

        _ = try await pool.frame(at: 1, for: active, using: immediateReader)
        #expect(pool.retainedByteCount == cost)
        withExtendedLifetime(idleAnimation) {}
    }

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
        #expect(pool.pool.retainedByteCount == firstFrameBytes + nextFrameBytes)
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

    @Test("A smaller active animation takes the budget and displaces the entire larger group")
    func admitsSmallestAnimationFirst() async throws {
        let image = try TestImageFactory.platformImage(width: 2)
        let cost = try #require(image.rasterByteCount)
        let memory = try ImageMemoryConfiguration(total: .bytes(4 * cost), animationFrames: .bytes(3 * cost))
        let pool = ImageAnimationFramePool(byteLimit: memory.animationFrameByteLimit)
        let largeReader = ImmediateFrameReader(images: [image, image, image])
        let smallReader = ImmediateFrameReader(images: [image, image])
        let large = try sharedAnimation(estimatedFrameBytes: cost, frameCount: 3) { largeReader }
        let small = try sharedAnimation(estimatedFrameBytes: cost) { smallReader }
        let largePlayback = try #require(pool.join(large))
        defer { pool.leave(largePlayback) }

        for index in 0..<3 {
            _ = try await pool.frame(at: index, for: largePlayback, using: largeReader)
        }
        let smallPlayback = try #require(pool.join(small))
        #expect(pool.retainedByteCount == 3 * cost)
        _ = try await pool.frame(at: 0, for: smallPlayback, using: smallReader)
        #expect(pool.retainedByteCount == cost)
        for index in [1, 0, 1] {
            _ = try await pool.frame(at: index, for: smallPlayback, using: smallReader)
        }
        #expect(await smallReader.requestedIndices == [0, 1])

        for index in 0..<3 {
            _ = try await pool.frame(at: index, for: largePlayback, using: largeReader)
        }
        #expect(await largeReader.requestedIndices == [0, 1, 2, 0, 1, 2])
        #expect(pool.retainedByteCount == 2 * cost)

        pool.leave(smallPlayback)
        for _ in 0..<2 {
            _ = try await pool.frame(at: 0, for: largePlayback, using: largeReader)
        }
        #expect(await largeReader.requestedIndices == [0, 1, 2, 0, 1, 2, 0])
        #expect(pool.retainedByteCount == 3 * cost)
    }

    @Test("Measured frame bytes can change which complete animation is admitted")
    func readmitsUsingMeasuredFrameBytes() async throws {
        let smallFrame = try TestImageFactory.platformImage(width: 2)
        let largeFrame = try TestImageFactory.platformImage(width: 2, height: 3)
        let cost = try #require(smallFrame.rasterByteCount)
        try #require(largeFrame.rasterByteCount == 3 * cost)
        let underestimatedReader = ImmediateFrameReader(images: [largeFrame, smallFrame])
        let accurateReader = ImmediateFrameReader(images: [smallFrame, smallFrame])
        let underestimated = try sharedAnimation(estimatedFrameBytes: cost) { underestimatedReader }
        let accurate = try sharedAnimation(estimatedFrameBytes: cost) { accurateReader }
        let pool = ImageAnimationFramePool(byteLimit: 4 * cost)
        let first = try #require(pool.join(underestimated))
        let second = try #require(pool.join(accurate))
        defer {
            pool.leave(first)
            pool.leave(second)
        }

        #expect(try await pool.frame(at: 0, for: first, using: underestimatedReader) === largeFrame)
        #expect(pool.retainedByteCount == 0)
        for index in [0, 1, 0, 1] {
            _ = try await pool.frame(at: index, for: second, using: accurateReader)
        }
        _ = try await pool.frame(at: 0, for: first, using: underestimatedReader)
        #expect(await accurateReader.requestedIndices == [0, 1])
        #expect(await underestimatedReader.requestedIndices == [0, 0])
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

    @Test("An offscreen group is evicted before a larger active group that lost admission")
    func evictsOffscreenAnimationsFirst() async throws {
        let image = try TestImageFactory.platformImage(width: 2)
        let cost = try #require(image.rasterByteCount)
        let offscreenReader = ImmediateFrameReader(images: [image, image])
        let largeReader = ImmediateFrameReader(images: [image, image, image, image])
        let newcomerReader = ImmediateFrameReader(images: [image, image])
        let offscreen = try sharedAnimation(estimatedFrameBytes: cost) { offscreenReader }
        let large = try sharedAnimation(estimatedFrameBytes: cost, frameCount: 4) { largeReader }
        let newcomer = try sharedAnimation(estimatedFrameBytes: cost) { newcomerReader }
        let pool = ImageAnimationFramePool(byteLimit: 5 * cost)

        let original = try #require(pool.join(offscreen))
        for index in 0..<2 {
            _ = try await pool.frame(at: index, for: original, using: offscreenReader)
        }
        pool.leave(original)
        let largePlayback = try #require(pool.join(large))
        defer { pool.leave(largePlayback) }
        for index in 0..<3 {
            _ = try await pool.frame(at: index, for: largePlayback, using: largeReader)
        }
        #expect(pool.retainedByteCount == 5 * cost)

        let newcomerPlayback = try #require(pool.join(newcomer))
        defer { pool.leave(newcomerPlayback) }
        _ = try await pool.frame(at: 0, for: newcomerPlayback, using: newcomerReader)
        #expect(pool.retainedByteCount == 4 * cost)
        _ = try await pool.frame(at: 0, for: largePlayback, using: largeReader)
        #expect(await largeReader.requestedIndices == [0, 1, 2])

        let returning = try #require(pool.join(offscreen))
        defer { pool.leave(returning) }
        for index in 0..<2 {
            _ = try await pool.frame(at: index, for: returning, using: offscreenReader)
        }
        #expect(await offscreenReader.requestedIndices == [0, 1, 0, 1])
    }

    @Test("The default 8 MiB pool evicts the largest offscreen animation as a group")
    func evictsLargestOffscreenAnimation() async throws {
        let mib = 1024 * 1024
        let smallFrame = try TestImageFactory.platformImage(width: 1024, height: 256)
        let largeFrame = try TestImageFactory.platformImage(width: 1024, height: 512)
        try #require(smallFrame.rasterByteCount == mib)
        try #require(largeFrame.rasterByteCount == 2 * mib)
        let smallReader = ImmediateFrameReader(images: [smallFrame, smallFrame])
        let largeReader = ImmediateFrameReader(images: [largeFrame, largeFrame])
        let newcomerReader = ImmediateFrameReader(images: [largeFrame, largeFrame])
        let small = try sharedAnimation(estimatedFrameBytes: mib) { smallReader }
        let large = try sharedAnimation(estimatedFrameBytes: 2 * mib) { largeReader }
        let newcomer = try sharedAnimation(estimatedFrameBytes: 2 * mib) { newcomerReader }
        let pool = ImageAnimationFramePool()

        for (animation, reader) in [(small, smallReader), (large, largeReader)] {
            let playback = try #require(pool.join(animation))
            for index in 0..<2 {
                _ = try await pool.frame(at: index, for: playback, using: reader)
            }
            pool.leave(playback)
        }
        #expect(pool.retainedByteCount == 6 * mib)

        let newcomerPlayback = try #require(pool.join(newcomer))
        defer { pool.leave(newcomerPlayback) }
        _ = try await pool.frame(at: 0, for: newcomerPlayback, using: newcomerReader)
        #expect(pool.retainedByteCount == 8 * mib)
        _ = try await pool.frame(at: 1, for: newcomerPlayback, using: newcomerReader)
        #expect(pool.retainedByteCount == 6 * mib)

        let returningSmall = try #require(pool.join(small))
        defer { pool.leave(returningSmall) }
        let returningLarge = try #require(pool.join(large))
        defer { pool.leave(returningLarge) }
        for index in 0..<2 {
            _ = try await pool.frame(at: index, for: returningSmall, using: smallReader)
            _ = try await pool.frame(at: index, for: returningLarge, using: largeReader)
        }
        #expect(await smallReader.requestedIndices == [0, 1])
        #expect(await largeReader.requestedIndices == [0, 1, 0, 1])
        #expect(pool.retainedByteCount == 6 * mib)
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
