//
//  ImageMemoryConfiguration.swift
//  Iris
//
//  Created by weixi on 2026/12/6.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

/// Splits one memory budget between cached image containers and decoded animation frames.
public struct ImageMemoryConfiguration: Sendable {
    public enum Total: Sendable {
        case bytes(Int)
        /// A fraction in `0...1` of device memory, capped at `maximumBytes`.
        case physicalMemoryFraction(Double, maximumBytes: Int)
    }

    public enum AnimationFrames: Sendable {
        case bytes(Int)
        /// A fraction in `0...1` of the resolved total cache budget.
        case fractionOfTotal(Double)
    }

    public let totalByteLimit: Int
    public let animationFrameByteLimit: Int

    /// The remaining budget for static and animated image containers.
    public var imageCacheByteLimit: Int { totalByteLimit - animationFrameByteLimit }

    /// By default, reserves 8 MiB for frames and 56 MiB for image containers.
    public init(
        total: Total = .bytes(64 * 1024 * 1024),
        animationFrames: AnimationFrames = .fractionOfTotal(0.125),
    ) throws(ImageMemoryConfigurationError) {
        try self.init(
            total: total,
            animationFrames: animationFrames,
            physicalMemory: ProcessInfo.processInfo.physicalMemory,
        )
    }

    init(
        total: Total,
        animationFrames: AnimationFrames,
        physicalMemory: UInt64,
    ) throws(ImageMemoryConfigurationError) {
        let totalBytes: Int
        switch total {
        case let .bytes(bytes):
            guard bytes >= 0 else { throw .invalidTotalByteLimit }
            totalBytes = bytes
        case let .physicalMemoryFraction(fraction, maximumBytes):
            guard maximumBytes >= 0 else { throw .invalidTotalByteLimit }
            guard (0...1).contains(fraction) else { throw .invalidPhysicalMemoryFraction }
            totalBytes = Self.byteCount(fraction, of: physicalMemory, cappedAt: maximumBytes)
        }

        let frameBytes: Int
        switch animationFrames {
        case let .bytes(bytes):
            guard bytes >= 0 else { throw .invalidAnimationFrameByteLimit }
            guard bytes <= totalBytes else { throw .animationFramesExceedTotal }
            frameBytes = bytes
        case let .fractionOfTotal(fraction):
            guard (0...1).contains(fraction) else { throw .invalidAnimationFrameFraction }
            frameBytes = Self.byteCount(fraction, of: UInt64(totalBytes), cappedAt: totalBytes)
        }

        totalByteLimit = totalBytes
        animationFrameByteLimit = frameBytes
    }

    private static func byteCount(_ fraction: Double, of bytes: UInt64, cappedAt limit: Int) -> Int {
        let scaled = Double(bytes) * fraction
        // Return the original integer cap before converting a rounded Double near Int.max.
        return scaled >= Double(limit) ? limit : Int(scaled)
    }
}

public enum ImageMemoryConfigurationError: Error, Equatable, Sendable {
    case invalidTotalByteLimit
    case invalidPhysicalMemoryFraction
    case invalidAnimationFrameByteLimit
    case invalidAnimationFrameFraction
    case animationFramesExceedTotal
}
