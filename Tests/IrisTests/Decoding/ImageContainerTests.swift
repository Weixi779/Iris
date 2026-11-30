//
//  ImageContainerTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/2.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
@testable import Iris
import IrisTestSupport
import Testing

@Suite("Image container domain")
struct ImageContainerTests {
    @Test("Animation source requires at least two frames")
    func sourceFrameCount() throws {
        do {
            _ = try AnyImageAnimationSource(
                AnimationSourceStub(frameDurations: [.milliseconds(100)]),
            )
            Issue.record("Expected an invalid frame count error")
        } catch let error as ImageAnimationError {
            #expect(error == .invalidFrameCount(1))
        }
    }

    @Test(
        "Animation source requires positive frame durations",
        arguments: [Duration.zero, .milliseconds(-1)],
    )
    func frameDuration(_ invalidDuration: Duration) {
        do {
            _ = try AnyImageAnimationSource(
                AnimationSourceStub(
                    frameDurations: [.milliseconds(100), invalidDuration],
                ),
            )
            Issue.record("Expected an invalid duration error")
        } catch let error as ImageAnimationError {
            #expect(error == .invalidFrameDuration)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Animation source rejects an unrepresentable total duration")
    func totalDurationOverflow() {
        do {
            _ = try AnyImageAnimationSource(
                AnimationSourceStub(
                    frameDurations: [.seconds(Int64.max), .seconds(1)],
                ),
            )
            Issue.record("Expected a total duration overflow error")
        } catch let error as ImageAnimationError {
            #expect(error == .totalDurationOverflow)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test(
        "Animation source rejects non-positive decoded byte estimates",
        arguments: [0, -1],
    )
    func estimatedDecodedByteCount(_ invalidByteCount: Int) {
        do {
            _ = try AnyImageAnimationSource(
                AnimationSourceStub(
                    frameDurations: [.milliseconds(100), .milliseconds(200)],
                    estimatedDecodedByteCounts: [8, invalidByteCount],
                ),
            )
            Issue.record("Expected an invalid byte estimate error")
        } catch let error as ImageAnimationError {
            #expect(
                error == .invalidEstimatedDecodedByteCount(
                    index: 1,
                    byteCount: invalidByteCount,
                ),
            )
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Type erasure snapshots timeline and frame costs exactly once")
    func snapshotsSourceMetadata() throws {
        let recorder = AnimationSourceRecorder()
        let source = AnimationSourceStub(
            frameDurations: [.milliseconds(100), .milliseconds(200)],
            estimatedDecodedByteCounts: [8, nil],
            recorder: recorder,
        )

        let erased = try AnyImageAnimationSource(source)

        #expect(erased.frameDurations == source.storedFrameDurations)
        #expect(erased.frameCount == 2)
        #expect(erased.estimatedDecodedByteCount(at: 0) == 8)
        #expect(erased.estimatedDecodedByteCount(at: 0) == 8)
        #expect(erased.estimatedDecodedByteCount(at: 1) == nil)
        #expect(erased.estimatedDecodedByteCount(at: 2) == nil)
        #expect(recorder.frameDurationsReadCount == 1)
        #expect(recorder.estimatedByteCountIndices == [0, 1])
    }

    @Test("Animation frame carries only its decoded image")
    func frameImage() throws {
        let image = try TestImageFactory.platformImage()

        let frame = ImageAnimationFrame(image: image)

        #expect(frame.image === image)
    }

    @Test("Animation source identity is stable across copies and unique per erasure")
    func animationSourceIdentity() throws {
        let source = AnimationSourceStub(
            frameDurations: [.milliseconds(100), .milliseconds(100)],
        )
        let erased = try AnyImageAnimationSource(source)
        let copy = erased
        let replacement = try AnyImageAnimationSource(source)

        #expect(copy.instanceIdentity == erased.instanceIdentity)
        #expect(replacement.instanceIdentity != erased.instanceIdentity)
    }
}

private struct AnimationSourceStub: ImageAnimationSource {
    let storedFrameDurations: [Duration]
    let repetition = ImageAnimationRepetition.finite(additionalRepeatCount: 0)

    private let estimatedDecodedByteCounts: [Int?]
    private let recorder: AnimationSourceRecorder?

    init(
        frameDurations: [Duration],
        estimatedDecodedByteCounts: [Int?] = [],
        recorder: AnimationSourceRecorder? = nil,
    ) {
        storedFrameDurations = frameDurations
        self.estimatedDecodedByteCounts = estimatedDecodedByteCounts
        self.recorder = recorder
    }

    var frameDurations: [Duration] {
        recorder?.recordFrameDurationsRead()
        return storedFrameDurations
    }

    func estimatedDecodedByteCount(at index: Int) -> Int? {
        recorder?.recordEstimatedByteCount(at: index)
        guard estimatedDecodedByteCounts.indices.contains(index) else {
            return nil
        }
        return estimatedDecodedByteCounts[index]
    }

    func makeSession() -> any ImageAnimationSession {
        EmptyAnimationSession()
    }
}

private actor EmptyAnimationSession: ImageAnimationSession {
    func frame(at index: Int) async throws -> ImageAnimationFrame {
        throw ImageAnimationError.frameIndexOutOfBounds(index: index, frameCount: 0)
    }
}

private final class AnimationSourceRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedFrameDurationsReadCount = 0
    private var storedEstimatedByteCountIndices: [Int] = []

    var frameDurationsReadCount: Int {
        lock.withLock { storedFrameDurationsReadCount }
    }

    var estimatedByteCountIndices: [Int] {
        lock.withLock { storedEstimatedByteCountIndices }
    }

    func recordFrameDurationsRead() {
        lock.withLock {
            storedFrameDurationsReadCount += 1
        }
    }

    func recordEstimatedByteCount(at index: Int) {
        lock.withLock {
            storedEstimatedByteCountIndices.append(index)
        }
    }
}
