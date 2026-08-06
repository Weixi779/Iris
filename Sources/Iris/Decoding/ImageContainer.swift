//
//  ImageContainer.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

import Foundation

public struct ImageContainer: @unchecked Sendable {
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

public struct ImageAnimationFrame: @unchecked Sendable {
    public let image: PlatformImage
    public let duration: Duration

    public init(image: PlatformImage, duration: Duration) throws {
        guard duration > .zero else {
            throw ImageAnimationError.invalidFrameDuration
        }
        self.image = image
        self.duration = duration
    }
}

public protocol ImageAnimationSession: Actor {
    func frame(at index: Int) async throws -> ImageAnimationFrame
}

public protocol ImageAnimationSource: Sendable {
    var frameCount: Int { get }
    var repetition: ImageAnimationRepetition { get }

    func makeSession() -> any ImageAnimationSession
}

public struct AnyImageAnimationSource: ImageAnimationSource {
    public let frameCount: Int
    public let repetition: ImageAnimationRepetition

    private let makeSessionClosure: @Sendable () -> any ImageAnimationSession

    public init<Source: ImageAnimationSource>(_ source: Source) throws {
        guard source.frameCount >= 2 else {
            throw ImageAnimationError.invalidFrameCount(source.frameCount)
        }
        frameCount = source.frameCount
        repetition = source.repetition
        makeSessionClosure = source.makeSession
    }

    public func makeSession() -> any ImageAnimationSession {
        makeSessionClosure()
    }
}

public enum ImageAnimationError: Error, Equatable, Sendable {
    case invalidFrameCount(Int)
    case invalidFrameDuration
    case frameIndexOutOfBounds(index: Int, frameCount: Int)
}
