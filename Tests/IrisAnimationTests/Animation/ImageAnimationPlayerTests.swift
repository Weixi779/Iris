//
//  ImageAnimationPlayerTests.swift
//  IrisAnimationTests
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import Iris
@testable import IrisAnimation
import IrisTestSupport
import Testing

@Suite("Image animation player", .timeLimit(.minutes(1)))
@MainActor
struct ImageAnimationPlayerTests {
    @Test("Playback waits for the real first frame before starting ticks")
    func preparesFrameZero() async throws {
        let fixture = try PlayerFixture(prefetchByteLimit: 0)

        fixture.player.isActive = true
        await fixture.session.waitForCallCount(1)

        #expect(fixture.player.phase == .preparingFrame0)
        #expect(!fixture.player.requiresTicks)
        #expect(fixture.recorder.images.isEmpty)

        await fixture.session.succeedNext(at: 0, with: fixture.frames[0])
        await fixture.recorder.waitForImageCount(1)

        #expect(fixture.player.phase == .playing)
        #expect(fixture.player.requiresTicks)
        #expect(fixture.player.currentFrameIndex == 0)
        #expect(fixture.recorder.images[0] === fixture.frames[0])
        fixture.player.stop()
    }

    @Test("A slow demanded frame remains valid and visible progress continues")
    func slowDemandMakesProgress() async throws {
        let fixture = try PlayerFixture(prefetchByteLimit: 0)
        fixture.player.isActive = true
        await fixture.session.waitForCallCount(1)
        await fixture.session.succeedNext(at: 0, with: fixture.frames[0])
        await fixture.recorder.waitForImageCount(1)

        fixture.player.tick(at: .zero)
        fixture.player.tick(at: .milliseconds(1_100))
        await fixture.session.waitForCallCount(2)

        fixture.player.tick(at: .milliseconds(2_100))
        #expect(await fixture.session.requestedIndices == [0, 1])

        await fixture.session.succeedNext(at: 1, with: fixture.frames[1])
        await fixture.recorder.waitForImageCount(2)
        await fixture.session.waitForCallCount(3)

        #expect(fixture.recorder.images[1] === fixture.frames[1])
        #expect(await fixture.session.requestedIndices == [0, 1, 0])

        await fixture.session.succeedNext(at: 0, with: fixture.frames[0])
        await fixture.recorder.waitForImageCount(3)
        fixture.player.stop()
    }

    @Test("An in-flight prefetch is promoted without decoding the frame twice")
    func promotesPrefetch() async throws {
        let fixture = try PlayerFixture(
            byteCounts: [nil, 1],
            prefetchByteLimit: 1,
        )
        fixture.player.isActive = true
        await fixture.session.waitForCallCount(1)
        await fixture.session.succeedNext(at: 0, with: fixture.frames[0])
        await fixture.recorder.waitForImageCount(1)
        await fixture.session.waitForCallCount(2)

        fixture.player.tick(at: .zero)
        fixture.player.tick(at: .milliseconds(1_100))
        #expect(await fixture.session.requestedIndices == [0, 1])

        await fixture.session.succeedNext(at: 1, with: fixture.frames[1])
        await fixture.recorder.waitForImageCount(2)

        #expect(fixture.player.currentFrameIndex == 1)
        #expect(await fixture.session.requestedIndices == [0, 1])
        fixture.player.stop()
    }

    @Test("A finite animation finishes without requesting an already displayed final frame")
    func finiteEndpoint() async throws {
        let fixture = try PlayerFixture(
            repetition: .finite(additionalRepeatCount: 0),
            prefetchByteLimit: 0,
        )
        fixture.player.isActive = true
        await fixture.session.waitForCallCount(1)
        await fixture.session.succeedNext(at: 0, with: fixture.frames[0])
        await fixture.recorder.waitForImageCount(1)

        fixture.player.tick(at: .zero)
        fixture.player.tick(at: .milliseconds(1_100))
        await fixture.session.waitForCallCount(2)
        await fixture.session.succeedNext(at: 1, with: fixture.frames[1])
        await fixture.recorder.waitForImageCount(2)

        fixture.player.tick(at: .milliseconds(2_100))

        #expect(fixture.player.phase == .finished)
        #expect(!fixture.player.requiresTicks)
        #expect(await fixture.session.requestedIndices == [0, 1])
    }

    @Test("The last finite frame does not wrap prefetch to frame zero")
    func finitePrefetchStopsAtEndpoint() async throws {
        let fixture = try PlayerFixture(
            repetition: .finite(additionalRepeatCount: 0),
            byteCounts: [1, 1],
            prefetchByteLimit: 1,
        )
        fixture.player.isActive = true
        await fixture.session.waitForCallCount(1)
        await fixture.session.succeedNext(at: 0, with: fixture.frames[0])
        await fixture.recorder.waitForImageCount(1)
        await fixture.session.waitForCallCount(2)

        fixture.player.tick(at: .zero)
        fixture.player.tick(at: .milliseconds(1_100))
        await fixture.session.succeedNext(at: 1, with: fixture.frames[1])
        await fixture.recorder.waitForImageCount(2)
        await Task.yield()

        #expect(await fixture.session.requestedIndices == [0, 1])

        fixture.player.tick(at: .milliseconds(2_100))

        #expect(fixture.player.phase == .finished)
        #expect(await fixture.session.requestedIndices == [0, 1])
    }

    @Test("The last finite iteration discards an earlier wrap prefetch")
    func finiteFinalIterationDiscardsWrapPrefetch() async throws {
        let fixture = try PlayerFixture(
            repetition: .finite(additionalRepeatCount: 1),
            byteCounts: [1, 1],
            prefetchByteLimit: 1,
        )
        fixture.player.isActive = true
        await fixture.session.waitForCallCount(1)
        await fixture.session.succeedNext(at: 0, with: fixture.frames[0])
        await fixture.recorder.waitForImageCount(1)
        await fixture.session.waitForCallCount(2)

        fixture.player.tick(at: .zero)
        fixture.player.tick(at: .milliseconds(1_100))
        await fixture.session.succeedNext(at: 1, with: fixture.frames[1])
        await fixture.recorder.waitForImageCount(2)
        await fixture.session.waitForCallCount(3)

        #expect(await fixture.session.requestedIndices == [0, 1, 0])

        fixture.player.tick(at: .milliseconds(3_100))
        await fixture.session.waitForCancellationCount(1)

        #expect(await fixture.session.cancelledIndices == [0])
        #expect(fixture.player.currentFrameIndex == 1)
        #expect(fixture.recorder.images.count == 2)

        let lateFrame = try TestImageFactory.platformImage(width: 4)
        await fixture.session.succeedNext(at: 0, with: lateFrame)
        await fixture.session.waitForCompletedCallCount(3)

        #expect(fixture.player.currentFrameIndex == 1)
        #expect(fixture.player.currentImage === fixture.frames[1])
        #expect(fixture.recorder.images.count == 2)

        fixture.player.tick(at: .milliseconds(4_100))

        #expect(fixture.player.phase == .finished)
        #expect(await fixture.session.requestedIndices == [0, 1, 0])
    }

    @Test("An inactive replay stays ready on the last successful frame")
    func inactiveReplayPreservesLastSuccessfulFrameUntilFrameZeroArrives() async throws {
        let fixture = try PlayerFixture(
            repetition: .finite(additionalRepeatCount: 0),
            prefetchByteLimit: 0,
        )
        fixture.player.isActive = true
        await fixture.session.waitForCallCount(1)
        await fixture.session.succeedNext(at: 0, with: fixture.frames[0])
        await fixture.recorder.waitForImageCount(1)

        fixture.player.tick(at: .zero)
        fixture.player.tick(at: .milliseconds(1_100))
        await fixture.session.waitForCallCount(2)
        await fixture.session.succeedNext(at: 1, with: fixture.frames[1])
        await fixture.recorder.waitForImageCount(2)
        fixture.player.tick(at: .milliseconds(2_100))

        #expect(fixture.player.phase == .finished)
        #expect(fixture.player.currentImage === fixture.frames[1])

        fixture.player.isActive = false
        fixture.player.isPlayRequested = false
        fixture.player.isPlayRequested = true

        #expect(fixture.player.phase == .ready)
        #expect(fixture.player.currentFrameIndex == nil)
        #expect(fixture.player.currentImage === fixture.frames[1])
        #expect(fixture.recorder.images.count == 2)

        fixture.player.isActive = true
        await fixture.session.waitForCallCount(3)

        #expect(fixture.player.phase == .preparingFrame0)
        #expect(fixture.player.currentImage === fixture.frames[1])
        #expect(fixture.recorder.images.count == 2)

        await fixture.session.succeedNext(at: 0, with: fixture.frames[0])
        await fixture.recorder.waitForImageCount(3)

        #expect(fixture.player.phase == .playing)
        #expect(fixture.player.currentFrameIndex == 0)
        #expect(fixture.player.currentImage === fixture.frames[0])
        #expect(fixture.recorder.images[2] === fixture.frames[0])
        fixture.player.stop()
    }

    @Test("A speculative prefetch failure does not fail playback")
    func prefetchFailureIsNonterminal() async throws {
        let fixture = try PlayerFixture(
            byteCounts: [nil, 1],
            prefetchByteLimit: 1,
        )
        fixture.player.isActive = true
        await fixture.session.waitForCallCount(1)
        await fixture.session.succeedNext(at: 0, with: fixture.frames[0])
        await fixture.recorder.waitForImageCount(1)
        await fixture.session.waitForCallCount(2)

        await fixture.session.failNext(at: 1)
        await fixture.session.waitForCompletedCallCount(2)

        #expect(fixture.player.phase == .playing)
        #expect(fixture.player.requiresTicks)
        fixture.player.tick(at: .milliseconds(100))
        #expect(await fixture.session.requestedIndices == [0, 1])
        fixture.player.stop()
    }
}

@MainActor
private struct PlayerFixture {
    let frames: [PlatformImage]
    let session: ControlledPlayerSession
    let recorder: PlayerImageRecorder
    let player: ImageAnimationPlayer

    init(
        durations: [Duration] = [.seconds(1), .seconds(1)],
        repetition: ImageAnimationRepetition = .infinite,
        byteCounts: [Int?] = [nil, nil],
        prefetchByteLimit: UInt,
    ) throws {
        let poster = try TestImageFactory.platformImage(width: 1)
        let frames = [
            try TestImageFactory.platformImage(width: 2),
            try TestImageFactory.platformImage(width: 3),
        ]
        let session = ControlledPlayerSession()
        let source = try AnyImageAnimationSource(
            ControlledPlayerSource(
                frameDurations: durations,
                repetition: repetition,
                byteCounts: byteCounts,
                session: session,
            ),
        )
        let recorder = PlayerImageRecorder()
        guard let player = ImageAnimationPlayer(
            container: ImageContainer(
                image: poster,
                animation: .animated(source),
            ),
            prefetchByteLimit: prefetchByteLimit,
            onImageChange: { image in
                recorder.record(image)
            },
            onRequiresTicksChange: { _ in },
        ) else {
            throw ControlledPlayerError.expectedAnimatedPlayer
        }

        self.frames = frames
        self.session = session
        self.recorder = recorder
        self.player = player
    }
}

private struct ControlledPlayerSource: ImageAnimationSource {
    let frameDurations: [Duration]
    let repetition: ImageAnimationRepetition
    let byteCounts: [Int?]
    let session: ControlledPlayerSession

    func estimatedDecodedByteCount(at index: Int) -> Int? {
        byteCounts[index]
    }

    func makeSession() -> any ImageAnimationSession {
        session
    }
}

private actor ControlledPlayerSession: ImageAnimationSession {
    private struct PendingCall {
        let index: Int
        let continuation: CheckedContinuation<ImageAnimationFrame, Error>
    }

    private(set) var requestedIndices: [Int] = []
    private var pendingCalls: [PendingCall] = []
    private var callCountWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var completedCallCount = 0
    private var completionWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private(set) var cancelledIndices: [Int] = []
    private var cancellationWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func frame(at index: Int) async throws -> ImageAnimationFrame {
        requestedIndices.append(index)
        resumeSatisfiedCallCountWaiters()
        do {
            let frame = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    pendingCalls.append(PendingCall(index: index, continuation: continuation))
                }
            } onCancel: {
                Task {
                    await self.recordCancellation(at: index)
                }
            }
            completedCallCount += 1
            resumeSatisfiedCompletionWaiters()
            return frame
        } catch {
            completedCallCount += 1
            resumeSatisfiedCompletionWaiters()
            throw error
        }
    }

    func waitForCallCount(_ count: Int) async {
        guard requestedIndices.count < count else { return }
        await withCheckedContinuation { continuation in
            callCountWaiters.append((count, continuation))
        }
    }

    func waitForCompletedCallCount(_ count: Int) async {
        guard completedCallCount < count else { return }
        await withCheckedContinuation { continuation in
            completionWaiters.append((count, continuation))
        }
    }

    func waitForCancellationCount(_ count: Int) async {
        guard cancelledIndices.count < count else { return }
        await withCheckedContinuation { continuation in
            cancellationWaiters.append((count, continuation))
        }
    }

    func succeedNext(at index: Int, with image: PlatformImage) {
        guard let callIndex = pendingCalls.firstIndex(where: { $0.index == index }) else {
            Issue.record("No pending animation frame request for index \(index)")
            return
        }
        let call = pendingCalls.remove(at: callIndex)
        call.continuation.resume(returning: ImageAnimationFrame(image: image))
    }

    func failNext(at index: Int) {
        guard let callIndex = pendingCalls.firstIndex(where: { $0.index == index }) else {
            Issue.record("No pending animation frame request for index \(index)")
            return
        }
        let call = pendingCalls.remove(at: callIndex)
        call.continuation.resume(throwing: ControlledPlayerError.expectedFailure)
    }

    private func recordCancellation(at index: Int) {
        cancelledIndices.append(index)
        var pending: [(Int, CheckedContinuation<Void, Never>)] = []
        for waiter in cancellationWaiters {
            if cancelledIndices.count >= waiter.0 {
                waiter.1.resume()
            } else {
                pending.append(waiter)
            }
        }
        cancellationWaiters = pending
    }

    private func resumeSatisfiedCallCountWaiters() {
        var pending: [(Int, CheckedContinuation<Void, Never>)] = []
        for waiter in callCountWaiters {
            if requestedIndices.count >= waiter.0 {
                waiter.1.resume()
            } else {
                pending.append(waiter)
            }
        }
        callCountWaiters = pending
    }

    private func resumeSatisfiedCompletionWaiters() {
        var pending: [(Int, CheckedContinuation<Void, Never>)] = []
        for waiter in completionWaiters {
            if completedCallCount >= waiter.0 {
                waiter.1.resume()
            } else {
                pending.append(waiter)
            }
        }
        completionWaiters = pending
    }
}

@MainActor
private final class PlayerImageRecorder {
    private(set) var images: [PlatformImage] = []
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func record(_ image: PlatformImage) {
        images.append(image)
        var pending: [(Int, CheckedContinuation<Void, Never>)] = []
        for waiter in waiters {
            if images.count >= waiter.0 {
                waiter.1.resume()
            } else {
                pending.append(waiter)
            }
        }
        waiters = pending
    }

    func waitForImageCount(_ count: Int) async {
        guard images.count < count else { return }
        await withCheckedContinuation { continuation in
            waiters.append((count, continuation))
        }
    }
}

private enum ControlledPlayerError: Error {
    case expectedFailure
    case expectedAnimatedPlayer
}
