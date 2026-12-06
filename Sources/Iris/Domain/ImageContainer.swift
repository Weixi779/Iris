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
    public let animation: ImageAnimation

    public init(image: PlatformImage, animation: ImageAnimation) {
        self.image = image
        self.animation = animation
    }
}

public enum ImageAnimation: Sendable {
    case poster
    case animated(AnyImageAnimationSource)
}

public enum ImageAnimationRepetition: Hashable, Sendable {
    case infinite
    case finite(additionalRepeatCount: UInt)
}

/// A decoded platform image for one animation frame.
public struct ImageAnimationFrame: Sendable {
    public let image: PlatformImage

    public init(image: PlatformImage) {
        self.image = image
    }
}

/// Per-consumer mutable decoding state for an animation source.
///
/// A session must serve every valid index in its source's
/// `0..<frameDurations.count` range. Actor isolation protects that consumer's
/// mutable state; sessions returned for different consumers must not share
/// mutable playback or decoding state.
public protocol ImageAnimationSession: Actor {
    /// Decodes the frame at a valid source index.
    func frame(at index: Int) async throws -> ImageAnimationFrame
}

/// Immutable animation metadata plus a factory for per-consumer frame sessions.
///
/// `frameDurations` must contain at least two positive durations whose sum does
/// not exceed `Duration.seconds(Int64.max)`.
///
/// `AnyImageAnimationSource` snapshots durations, repetition, and every frame
/// estimate during initialization and throws `ImageAnimationError` when these
/// admission rules are violated. `makeSession()` must return a new independent
/// session for each consumer.
public protocol ImageAnimationSource: Sendable {
    /// Immutable presentation duration for each frame, in playback order.
    var frameDurations: [Duration] { get }

    /// The repetition behavior after the first complete iteration.
    var repetition: ImageAnimationRepetition { get }

    /// Estimated bytes retained with the source, including its encoded data
    /// and frame durations. The container image and playback-session memory
    /// are budgeted separately. Return `nil` if the cost is unknown.
    var estimatedRetainedByteCount: Int? { get }

    /// Returns a positive decoded-memory estimate, or `nil` when it is unknown.
    ///
    /// Type erasure calls this exactly once for each valid frame index.
    func estimatedDecodedByteCount(at index: Int) -> Int?

    /// Creates a new independent decoding session for one consumer.
    func makeSession() -> any ImageAnimationSession
}

public extension ImageAnimationSource {
    var frameCount: Int { frameDurations.count }

    var estimatedRetainedByteCount: Int? { nil }

    func estimatedDecodedByteCount(at index: Int) -> Int? {
        nil
    }
}

/// A validated immutable snapshot of an `ImageAnimationSource`.
public struct AnyImageAnimationSource: ImageAnimationSource {
    public let frameDurations: [Duration]
    public let repetition: ImageAnimationRepetition
    public let estimatedRetainedByteCount: Int?

    private let estimatedDecodedByteCounts: [Int?]
    private let identityToken = ImageAnimationSourceIdentityToken()
    private let makeSessionClosure: @Sendable () -> any ImageAnimationSession

    /// Snapshots the source metadata and validates its animation admission rules.
    public init<Source: ImageAnimationSource>(_ source: Source) throws {
        let frameDurations = source.frameDurations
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
            let byteCount = source.estimatedDecodedByteCount(at: index)
            if let byteCount, byteCount <= 0 {
                throw ImageAnimationError.invalidEstimatedDecodedByteCount(
                    index: index,
                    byteCount: byteCount,
                )
            }
            estimatedDecodedByteCounts.append(byteCount)
        }

        self.frameDurations = frameDurations
        repetition = source.repetition
        self.estimatedDecodedByteCounts = estimatedDecodedByteCounts
        if let estimate = source.estimatedRetainedByteCount, estimate >= 0 {
            let (snapshotBytes, snapshotOverflow) = frameDurations.count.multipliedReportingOverflow(
                by: MemoryLayout<Int?>.stride,
            )
            let (total, totalOverflow) = estimate.addingReportingOverflow(snapshotBytes)
            estimatedRetainedByteCount = snapshotOverflow || totalOverflow ? nil : total
        } else {
            estimatedRetainedByteCount = nil
        }
        makeSessionClosure = source.makeSession
    }

    public func estimatedDecodedByteCount(at index: Int) -> Int? {
        guard estimatedDecodedByteCounts.indices.contains(index) else {
            return nil
        }
        return estimatedDecodedByteCounts[index]
    }

    public func makeSession() -> any ImageAnimationSession {
        makeSessionClosure()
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

private final class ImageAnimationSourceIdentityToken: Sendable {}
