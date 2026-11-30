//
//  AnimatedNetworkImageRendererTests.swift
//  IrisAnimationTests
//
//  Created by weixi on 2026/8/11.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import Iris
@testable import IrisAnimation
import IrisPresentation
import IrisTestSupport
import Testing

@Suite("SwiftUI animated network image renderer")
@MainActor
struct AnimatedNetworkImageRendererTests {
    @Test("The Presentation entry point accepts the animated Renderer")
    func publicEntryPoint() throws {
        let pipeline = ImagePipeline(
            networkProvider: AnimationEntryPointProvider(),
        )
        let request = try ImageRequest(
            url: #require(URL(string: "https://example.test/animated.gif")),
            displayScale: 2,
        )

        let view = NetworkImage(
            request: request,
            pipeline: pipeline,
            renderer: AnimatedNetworkImageRenderer(),
        )

        _ = view
    }

    @Test("Animated content identity follows image, Source, and prefetch policy")
    func contentIdentity() throws {
        let image = try TestImageFactory.platformImage()
        let firstSource = try AnyImageAnimationSource(
            PresentationAnimationSource(
                session: PresentationAnimationSession(image: image),
            ),
        )
        let replacementSource = try AnyImageAnimationSource(
            PresentationAnimationSource(
                session: PresentationAnimationSession(image: image),
            ),
        )
        let firstContainer = ImageContainer(
            image: image,
            animation: .animated(firstSource),
        )
        let firstCopy = firstContainer
        let replacement = ImageContainer(
            image: image,
            animation: .animated(replacementSource),
        )

        let identity = AnimatedNetworkImageContentIdentity(
            container: firstContainer,
            prefetchByteLimit: 1,
        )

        #expect(
            identity
                == AnimatedNetworkImageContentIdentity(
                    container: firstCopy,
                    prefetchByteLimit: 1,
                ),
        )
        #expect(
            identity
                != AnimatedNetworkImageContentIdentity(
                    container: replacement,
                    prefetchByteLimit: 1,
                ),
        )
        #expect(
            identity
                != AnimatedNetworkImageContentIdentity(
                    container: firstContainer,
                    prefetchByteLimit: 2,
                ),
        )
    }

    @Test("A poster remains immediately available without ticks")
    func poster() throws {
        let image = try TestImageFactory.platformImage()
        let model = NetworkImagePresentationModel(
            container: ImageContainer(image: image, animation: .poster),
            prefetchByteLimit: 16 * 1024 * 1024,
        )

        model.updatePlayback(isPlayRequested: true, isActive: true)

        #expect(model.image === image)
        #expect(!model.requiresTicks)
    }

    @Test("Animation requires both playback intent and an active scene")
    func playbackPolicy() async throws {
        let poster = try TestImageFactory.platformImage()
        let firstFrame = try TestImageFactory.platformImage(width: 2)
        let session = PresentationAnimationSession(image: firstFrame)
        let source = try AnyImageAnimationSource(
            PresentationAnimationSource(session: session),
        )
        let model = NetworkImagePresentationModel(
            container: ImageContainer(
                image: poster,
                animation: .animated(source),
            ),
            prefetchByteLimit: 0,
        )

        model.updatePlayback(isPlayRequested: false, isActive: true)
        #expect(await session.requestedIndices.isEmpty)

        model.updatePlayback(isPlayRequested: true, isActive: true)
        await session.frameRequested.wait()

        #expect(await session.requestedIndices == [0])
    }
}

private struct AnimationEntryPointProvider: ImageNetworkProvider {
    func request(for url: URL) -> ImageNetworkRequest {
        ImageNetworkRequest(identity: .unique()) {
            ImageNetworkResponse(data: Data(), urlResponse: nil)
        }
    }
}

private struct PresentationAnimationSource: ImageAnimationSource {
    let frameDurations: [Duration] = [.seconds(1), .seconds(1)]
    let repetition = ImageAnimationRepetition.infinite
    let session: PresentationAnimationSession

    func makeSession() -> any ImageAnimationSession {
        session
    }
}

private actor PresentationAnimationSession: ImageAnimationSession {
    nonisolated let frameRequested = TestGate()

    private let image: PlatformImage
    private(set) var requestedIndices: [Int] = []

    init(image: PlatformImage) {
        self.image = image
    }

    func frame(at index: Int) async throws -> ImageAnimationFrame {
        requestedIndices.append(index)
        await frameRequested.open()
        return ImageAnimationFrame(image: image)
    }
}
