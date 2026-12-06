//
//  ImageAnimationTimeline.swift
//  IrisAnimation
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import Iris

struct ImageAnimationTimeline {
    struct Position: Equatable {
        let frameIndex: Int
        let nextFrameIndex: Int?
        let isCompleted: Bool
    }

    let frameCount: Int

    private let repetition: ImageAnimationRepetition
    private let frameEndTimes: [Duration]
    private let iterationDuration: Duration
    private let divisionChunks: [Duration]

    init(animation: ImageAnimation) {
        frameCount = animation.frameCount
        repetition = animation.repetition

        var elapsed = Duration.zero
        frameEndTimes = animation.frameDurations.map { duration in
            elapsed += duration
            return elapsed
        }
        iterationDuration = elapsed
        divisionChunks = Self.divisionChunks(startingAt: elapsed)
    }

    func position(at elapsed: Duration) -> Position {
        let division = divide(
            max(.zero, elapsed),
        )

        if case let .finite(additionalRepeatCount) = repetition {
            if division.quotient.isGreater(than: additionalRepeatCount) {
                return Position(
                    frameIndex: frameCount - 1,
                    nextFrameIndex: nil,
                    isCompleted: true,
                )
            }
        }

        let frameIndex = frameEndTimes.firstIndex {
            division.remainder < $0
        } ?? frameCount - 1
        return Position(
            frameIndex: frameIndex,
            nextFrameIndex: nextFrameIndex(
                after: frameIndex,
                cycle: division.quotient,
            ),
            isCompleted: false,
        )
    }

    private func nextFrameIndex(
        after frameIndex: Int,
        cycle: CycleCount,
    ) -> Int? {
        guard frameIndex == frameCount - 1 else {
            return frameIndex + 1
        }

        switch repetition {
        case .infinite:
            return 0
        case let .finite(additionalRepeatCount):
            return cycle.isLess(than: additionalRepeatCount) ? 0 : nil
        }
    }

    private func divide(_ dividend: Duration) -> (
        quotient: CycleCount,
        remainder: Duration,
    ) {
        guard dividend >= iterationDuration else {
            return (.exact(0), dividend)
        }

        var quotient = CycleCount.exact(0)
        var remainder = dividend
        for (power, chunk) in divisionChunks.enumerated().reversed()
            where chunk <= remainder {
            remainder -= chunk
            quotient = quotient.adding(powerOfTwo: power)
        }
        return (quotient, remainder)
    }

    private static func divisionChunks(startingAt divisor: Duration) -> [Duration] {
        var chunks: [Duration] = []
        var duration = divisor
        while true {
            chunks.append(duration)
            guard duration <= maximumDuration - duration else {
                return chunks
            }
            duration += duration
        }
    }

    private static let maximumDuration = Duration(
        secondsComponent: Int64.max,
        attosecondsComponent: 999_999_999_999_999_999,
    )
}

private enum CycleCount {
    case exact(UInt)
    case overflow

    func adding(powerOfTwo power: Int) -> Self {
        guard case let .exact(value) = self,
              power < UInt.bitWidth
        else {
            return .overflow
        }

        let (sum, overflowed) = value.addingReportingOverflow(UInt(1) << power)
        return overflowed ? .overflow : .exact(sum)
    }

    func isGreater(than value: UInt) -> Bool {
        switch self {
        case let .exact(cycleCount):
            cycleCount > value
        case .overflow:
            true
        }
    }

    func isLess(than value: UInt) -> Bool {
        switch self {
        case let .exact(cycleCount):
            cycleCount < value
        case .overflow:
            false
        }
    }
}
