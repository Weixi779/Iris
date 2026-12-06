//
//  ImageMemoryConfigurationTests.swift
//  IrisTests
//
//  Created by weixi on 2026/12/6.
//  Copyright © 2026 Iris. All rights reserved.
//

@testable import Iris
import Testing

@Suite("Image memory configuration")
struct ImageMemoryConfigurationTests {
    private static let mib = 1024 * 1024

    @Test("The default splits 64 MiB between containers and frames")
    func defaultBudget() throws {
        let memory = try ImageMemoryConfiguration()

        #expect(memory.totalByteLimit == 64 * Self.mib)
        #expect(memory.imageCacheByteLimit == 56 * Self.mib)
        #expect(memory.animationFrameByteLimit == 8 * Self.mib)
    }

    @Test("A fixed frame share leaves the remainder for containers", arguments: [0, 9, 64])
    func fixedFrameShare(_ frameMiB: Int) throws {
        let memory = try ImageMemoryConfiguration(
            total: .bytes(64 * Self.mib),
            animationFrames: .bytes(frameMiB * Self.mib),
        )

        #expect(memory.animationFrameByteLimit == frameMiB * Self.mib)
        #expect(memory.imageCacheByteLimit == (64 - frameMiB) * Self.mib)
    }

    @Test("Physical memory is capped before splitting the budget", arguments: [4, 16])
    func physicalMemoryBudget(_ gib: UInt64) throws {
        let memory = try ImageMemoryConfiguration(
            total: .physicalMemoryFraction(1.0 / 64, maximumBytes: 128 * Self.mib),
            animationFrames: .fractionOfTotal(0.25),
            physicalMemory: gib * 1024 * 1024 * 1024,
        )

        let totalMiB = min(Int(gib) * 16, 128)
        #expect(memory.totalByteLimit == totalMiB * Self.mib)
        #expect(memory.animationFrameByteLimit == totalMiB / 4 * Self.mib)
        #expect(memory.imageCacheByteLimit + memory.animationFrameByteLimit == memory.totalByteLimit)
    }

    @Test("Fractional frame bytes round down, and the entire budget is representable")
    func fractionalByteBoundaries() throws {
        let rounded = try ImageMemoryConfiguration(total: .bytes(7), animationFrames: .fractionOfTotal(0.5))
        #expect(rounded.animationFrameByteLimit == 3)
        #expect(rounded.imageCacheByteLimit == 4)

        let allFrames = try ImageMemoryConfiguration(total: .bytes(Int.max), animationFrames: .fractionOfTotal(1))
        #expect(allFrames.animationFrameByteLimit == Int.max)
        #expect(allFrames.imageCacheByteLimit == 0)
    }

    @Test("Configuration rejects negative limits and a frame share larger than the total")
    func invalidByteLimits() {
        #expect(throws: ImageMemoryConfigurationError.invalidTotalByteLimit) {
            try ImageMemoryConfiguration(total: .bytes(-1))
        }
        #expect(throws: ImageMemoryConfigurationError.invalidTotalByteLimit) {
            try ImageMemoryConfiguration(total: .physicalMemoryFraction(0.1, maximumBytes: -1))
        }
        #expect(throws: ImageMemoryConfigurationError.invalidAnimationFrameByteLimit) {
            try ImageMemoryConfiguration(animationFrames: .bytes(-1))
        }
        #expect(throws: ImageMemoryConfigurationError.animationFramesExceedTotal) {
            try ImageMemoryConfiguration(total: .bytes(0), animationFrames: .bytes(1))
        }
    }

    @Test("Fractions must be finite and lie in zero through one", arguments: [-0.01, 1.01, Double.infinity, .nan])
    func invalidFractions(_ fraction: Double) {
        #expect(throws: ImageMemoryConfigurationError.invalidPhysicalMemoryFraction) {
            try ImageMemoryConfiguration(total: .physicalMemoryFraction(fraction, maximumBytes: 128 * Self.mib))
        }
        #expect(throws: ImageMemoryConfigurationError.invalidAnimationFrameFraction) {
            try ImageMemoryConfiguration(animationFrames: .fractionOfTotal(fraction))
        }
    }
}
