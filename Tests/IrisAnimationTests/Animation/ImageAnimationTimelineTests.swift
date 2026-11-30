//
//  ImageAnimationTimelineTests.swift
//  IrisAnimationTests
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import Iris
@testable import IrisAnimation
import Testing

@Suite("Image animation timeline")
struct ImageAnimationTimelineTests {
    @Test("Frame boundaries and a finite endpoint are exact")
    func finiteBoundaries() throws {
        let timeline = try timeline(
            durations: [.milliseconds(100), .milliseconds(200)],
            repetition: .finite(additionalRepeatCount: 0),
        )

        #expect(
            timeline.position(at: .zero)
                == .init(frameIndex: 0, nextFrameIndex: 1, isCompleted: false),
        )
        #expect(
            timeline.position(at: .milliseconds(99))
                == .init(frameIndex: 0, nextFrameIndex: 1, isCompleted: false),
        )
        #expect(
            timeline.position(at: .milliseconds(100))
                == .init(frameIndex: 1, nextFrameIndex: nil, isCompleted: false),
        )
        #expect(
            timeline.position(at: .milliseconds(299))
                == .init(frameIndex: 1, nextFrameIndex: nil, isCompleted: false),
        )
        #expect(
            timeline.position(at: .milliseconds(300))
                == .init(frameIndex: 1, nextFrameIndex: nil, isCompleted: true),
        )
    }

    @Test("An infinite timeline wraps without becoming terminal")
    func infiniteWrap() throws {
        let timeline = try timeline(
            durations: [.milliseconds(100), .milliseconds(200)],
            repetition: .infinite,
        )

        #expect(
            timeline.position(at: .milliseconds(300))
                == .init(frameIndex: 0, nextFrameIndex: 1, isCompleted: false),
        )
        #expect(
            timeline.position(at: .milliseconds(450))
                == .init(frameIndex: 1, nextFrameIndex: 0, isCompleted: false),
        )
    }

    @Test("A finite timeline only wraps before its final iteration")
    func finiteNextFrame() throws {
        let timeline = try timeline(
            durations: [.milliseconds(100), .milliseconds(200)],
            repetition: .finite(additionalRepeatCount: 1),
        )

        #expect(timeline.position(at: .milliseconds(299)).nextFrameIndex == 0)
        #expect(timeline.position(at: .milliseconds(599)).nextFrameIndex == nil)
        #expect(timeline.position(at: .milliseconds(600)).isCompleted)
    }

    @Test("The maximum finite repeat count does not overflow")
    func maximumRepeatCount() throws {
        let timeline = try timeline(
            durations: [.seconds(1), .seconds(1)],
            repetition: .finite(additionalRepeatCount: .max),
        )

        #expect(!timeline.position(at: .seconds(Int64.max)).isCompleted)
    }

    @Test("The maximum finite repeat count remains exact at its true endpoint")
    func maximumRepeatCountEndpoint() throws {
        let oneAttosecond = Duration(
            secondsComponent: 0,
            attosecondsComponent: 1,
        )
        let timeline = try timeline(
            durations: [oneAttosecond, oneAttosecond],
            repetition: .finite(additionalRepeatCount: .max),
        )
        var endpoint = oneAttosecond + oneAttosecond
        for _ in 0..<UInt.bitWidth {
            endpoint += endpoint
        }
        let finalCycleStart = endpoint - oneAttosecond - oneAttosecond
        let justBeforeEndpoint = endpoint - oneAttosecond

        #expect(
            timeline.position(at: finalCycleStart)
                == .init(frameIndex: 0, nextFrameIndex: 1, isCompleted: false),
        )
        #expect(
            timeline.position(at: justBeforeEndpoint)
                == .init(frameIndex: 1, nextFrameIndex: nil, isCompleted: false),
        )
        #expect(
            timeline.position(at: endpoint)
                == .init(frameIndex: 1, nextFrameIndex: nil, isCompleted: true),
        )
    }

    private func timeline(
        durations: [Duration],
        repetition: ImageAnimationRepetition,
    ) throws -> ImageAnimationTimeline {
        let source = try AnyImageAnimationSource(
            TimelineSource(
                frameDurations: durations,
                repetition: repetition,
            ),
        )
        return ImageAnimationTimeline(source: source)
    }
}

private struct TimelineSource: ImageAnimationSource {
    let frameDurations: [Duration]
    let repetition: ImageAnimationRepetition

    func makeSession() -> any ImageAnimationSession {
        TimelineSession()
    }
}

private actor TimelineSession: ImageAnimationSession {
    func frame(at index: Int) async throws -> ImageAnimationFrame {
        throw ImageAnimationError.frameIndexOutOfBounds(index: index, frameCount: 0)
    }
}
