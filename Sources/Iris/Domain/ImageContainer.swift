//
//  ImageContainer.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

public struct ImageContainer: Sendable {
    public let image: PlatformImage
    public let animation: ImageAnimation?

    public init(image: PlatformImage, animation: ImageAnimation? = nil) {
        self.image = image
        self.animation = animation
    }
}

public enum ImageAnimationRepetition: Hashable, Sendable {
    case infinite

    /// Repetitions after the initial play. Zero plays the animation once.
    case finite(additionalRepeatCount: UInt)
}

/// Per-consumer mutable decoding state for an animation.
///
/// A reader must serve every valid index in its animation's
/// `0..<frameDurations.count` range. Actor isolation protects that consumer's
/// mutable state. Readers returned for different consumers must not share
/// mutable playback or decoding state.
public protocol ImageFrameReader: Actor {
    /// Decodes the frame at a valid index.
    func frame(at index: Int) async throws -> PlatformImage
}

/// Validated animation metadata and a factory for independent frame readers.
public struct ImageAnimation: Sendable {
    public let frameDurations: [Duration]
    public let repetition: ImageAnimationRepetition
    /// Includes the frame-estimate table. The container image and per-reader
    /// memory are budgeted separately. `nil` indicates an unknown cost.
    public let estimatedRetainedByteCount: Int?

    public var frameCount: Int { frameDurations.count }

    private let estimatedDecodedByteCounts: [Int?]
    package let identityToken = ImageAnimationIdentityToken()
    private let makeFrameReaderClosure: @Sendable () -> any ImageFrameReader

    /// Only enable for factories whose readers produce equivalent images at the same index.
    package internal(set) var sharesDecodedFrames = false

    /// Validates at least two positive durations with a representable sum.
    ///
    /// Pass the cost of retained inputs (such as encoded data and durations)
    /// in `estimatedRetainedByteCount`. The initializer reads a positive
    /// decoded byte estimate or `nil` once per valid frame index.
    /// The factory must create a new independent reader for each consumer.
    public init(
        frameDurations: [Duration],
        repetition: ImageAnimationRepetition,
        estimatedRetainedByteCount: Int? = nil,
        estimatedDecodedByteCount: (Int) -> Int? = { _ in nil },
        makeFrameReader: @escaping @Sendable () -> any ImageFrameReader,
    ) throws {
        guard frameDurations.count >= 2 else {
            throw ImageAnimationError.invalidFrameCount(frameDurations.count)
        }

        var remainingDuration = Duration.seconds(Int64.max)
        for duration in frameDurations {
            guard duration > .zero else {
                throw ImageAnimationError.invalidFrameDuration
            }
            guard duration <= remainingDuration else {
                throw ImageAnimationError.totalDurationOverflow
            }
            remainingDuration -= duration
        }

        var estimatedDecodedByteCounts: [Int?] = []
        estimatedDecodedByteCounts.reserveCapacity(frameDurations.count)
        for index in frameDurations.indices {
            let byteCount = estimatedDecodedByteCount(index)
            if let byteCount, byteCount <= 0 {
                throw ImageAnimationError.invalidEstimatedDecodedByteCount(
                    index: index,
                    byteCount: byteCount,
                )
            }
            estimatedDecodedByteCounts.append(byteCount)
        }

        self.frameDurations = frameDurations
        self.repetition = repetition
        self.estimatedDecodedByteCounts = estimatedDecodedByteCounts
        if let estimate = estimatedRetainedByteCount, estimate >= 0 {
            let (snapshotBytes, snapshotOverflow) = frameDurations.count.multipliedReportingOverflow(
                by: MemoryLayout<Int?>.stride,
            )
            let (total, totalOverflow) = estimate.addingReportingOverflow(snapshotBytes)
            self.estimatedRetainedByteCount = snapshotOverflow || totalOverflow ? nil : total
        } else {
            self.estimatedRetainedByteCount = nil
        }
        makeFrameReaderClosure = makeFrameReader
    }

    public func estimatedDecodedByteCount(at index: Int) -> Int? {
        guard estimatedDecodedByteCounts.indices.contains(index) else {
            return nil
        }
        return estimatedDecodedByteCounts[index]
    }

    public func makeFrameReader() -> any ImageFrameReader {
        makeFrameReaderClosure()
    }

    package var instanceIdentity: ObjectIdentifier {
        ObjectIdentifier(identityToken)
    }
}

public enum ImageAnimationError: Error, Equatable, Sendable {
    case invalidFrameCount(Int)
    case invalidFrameDuration
    case totalDurationOverflow
    case invalidEstimatedDecodedByteCount(index: Int, byteCount: Int)
    case frameIndexOutOfBounds(index: Int, frameCount: Int)
}

package final class ImageAnimationIdentityToken: Sendable {}
