//
//  ImageContainerTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/2.
//

@testable import Iris
import Testing

@Suite("Image container domain")
struct ImageContainerTests {
    @Test("Animation source requires at least two frames")
    func sourceFrameCount() throws {
        do {
            _ = try AnyImageAnimationSource(OneFrameSource())
            Issue.record("Expected an invalid frame count error")
        } catch let error as ImageAnimationError {
            #expect(error == .invalidFrameCount(1))
        }
    }

    @Test("Animation frame requires a positive duration")
    func frameDuration() throws {
        do {
            _ = try ImageAnimationFrame(
                image: TestImageFactory.platformImage(),
                duration: .zero
            )
            Issue.record("Expected an invalid duration error")
        } catch let error as ImageAnimationError {
            #expect(error == .invalidFrameDuration)
        }
    }
}

private struct OneFrameSource: ImageAnimationSource {
    let frameCount = 1
    let repetition = ImageAnimationRepetition.finite(additionalRepeatCount: 0)

    func makeSession() -> any ImageAnimationSession {
        EmptyAnimationSession()
    }
}

private actor EmptyAnimationSession: ImageAnimationSession {
    func frame(at index: Int) async throws -> ImageAnimationFrame {
        throw ImageAnimationError.frameIndexOutOfBounds(index: index, frameCount: 0)
    }
}
