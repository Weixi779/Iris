//
//  ImageContainerTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/2.
//  Copyright © 2026 Iris. All rights reserved.
//

@testable import Iris
import Testing

@Suite("Image container domain")
struct ImageContainerTests {
    @Test("Animation requires at least two frames")
    func minimumFrameCount() {
        #expect(throws: ImageAnimationError.invalidFrameCount(1)) {
            _ = try ImageAnimation(frameDurations: [.milliseconds(100)], repetition: .infinite) {
                EmptyAnimationFrameReader()
            }
        }
    }

    @Test(
        "Animation requires positive frame durations",
        arguments: [Duration.zero, .milliseconds(-1)],
    )
    func frameDuration(_ invalidDuration: Duration) {
        #expect(throws: ImageAnimationError.invalidFrameDuration) {
            _ = try ImageAnimation(
                frameDurations: [.milliseconds(100), invalidDuration],
                repetition: .infinite,
            ) {
                EmptyAnimationFrameReader()
            }
        }
    }

    @Test("Animation rejects an unrepresentable total duration")
    func totalDurationOverflow() {
        #expect(throws: ImageAnimationError.totalDurationOverflow) {
            _ = try ImageAnimation(frameDurations: [.seconds(Int64.max), .seconds(1)], repetition: .infinite) {
                EmptyAnimationFrameReader()
            }
        }
    }

    @Test("Animation rejects non-positive decoded byte estimates", arguments: [0, -1])
    func estimatedDecodedByteCount(_ invalidByteCount: Int) {
        #expect(throws: ImageAnimationError.invalidEstimatedDecodedByteCount(index: 1, byteCount: invalidByteCount)) {
            _ = try ImageAnimation(
                frameDurations: [.milliseconds(100), .milliseconds(200)],
                repetition: .infinite,
                estimatedDecodedByteCount: { $0 == 0 ? 8 : invalidByteCount },
            ) {
                EmptyAnimationFrameReader()
            }
        }
    }

    @Test("Animation snapshots frame costs once and creates readers on demand")
    func snapshotsFrameCosts() throws {
        let durations: [Duration] = [.milliseconds(100), .milliseconds(200)]
        var estimatedIndices: [Int] = []
        let animation = try ImageAnimation(
            frameDurations: durations,
            repetition: .finite(additionalRepeatCount: 1),
            estimatedDecodedByteCount: { index in
                estimatedIndices.append(index)
                return index == 0 ? 8 : nil
            },
        ) {
            EmptyAnimationFrameReader()
        }

        #expect(animation.frameDurations == durations)
        #expect(animation.frameCount == 2)
        #expect(animation.repetition == .finite(additionalRepeatCount: 1))
        #expect(animation.estimatedDecodedByteCount(at: 0) == 8)
        #expect(animation.estimatedDecodedByteCount(at: 0) == 8)
        #expect(animation.estimatedDecodedByteCount(at: 1) == nil)
        #expect(animation.estimatedDecodedByteCount(at: 2) == nil)
        #expect(estimatedIndices == [0, 1])

        let firstReader = animation.makeFrameReader()
        let secondReader = animation.makeFrameReader()
        #expect(firstReader !== secondReader)
    }

    @Test("Animation identity is stable across copies and unique per construction")
    func animationIdentity() throws {
        let durations: [Duration] = [.milliseconds(100), .milliseconds(100)]
        let animation = try ImageAnimation(frameDurations: durations, repetition: .infinite) {
            EmptyAnimationFrameReader()
        }
        let copy = animation
        let replacement = try ImageAnimation(frameDurations: durations, repetition: .infinite) {
            EmptyAnimationFrameReader()
        }

        #expect(copy.instanceIdentity == animation.instanceIdentity)
        #expect(replacement.instanceIdentity != animation.instanceIdentity)
    }
}

private actor EmptyAnimationFrameReader: ImageFrameReader {
    func frame(at index: Int) async throws -> PlatformImage {
        throw ImageAnimationError.frameIndexOutOfBounds(index: index, frameCount: 0)
    }
}
