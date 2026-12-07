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
            networkClient: AnimationEntryPointClient(),
        )
        let request = try ImageRequest(
            url: #require(URL(string: "https://example.test/animated.gif")),
            displayScale: 2,
        )
        let framePool = ImageAnimationFramePool(memoryConfiguration: try ImageMemoryConfiguration())

        let view = NetworkImage(
            request: request,
            pipeline: pipeline,
            renderer: AnimatedNetworkImageRenderer(framePool: framePool),
        ).resizable()

        _ = view
    }

    @Test("Animated content identity follows image, animation, prefetch policy, and frame pool")
    func contentIdentity() throws {
        let image = try TestImageFactory.platformImage()
        let firstAnimation = try ImageAnimation(frameDurations: [.seconds(1), .seconds(1)], repetition: .infinite) {
            PresentationAnimationFrameReader(image: image)
        }
        let replacementAnimation = try ImageAnimation(frameDurations: [.seconds(1), .seconds(1)], repetition: .infinite) {
            PresentationAnimationFrameReader(image: image)
        }
        let firstContainer = ImageContainer(
            image: image,
            animation: firstAnimation,
        )
        let firstCopy = firstContainer
        let replacement = ImageContainer(
            image: image,
            animation: replacementAnimation,
        )

        let identity = AnimatedNetworkImageContentIdentity(
            container: firstContainer,
            prefetchByteLimit: 1,
            framePool: .shared,
        )

        #expect(
            identity
                == AnimatedNetworkImageContentIdentity(
                    container: firstCopy,
                    prefetchByteLimit: 1,
                    framePool: .shared,
                ),
        )
        #expect(
            identity
                != AnimatedNetworkImageContentIdentity(
                    container: replacement,
                    prefetchByteLimit: 1,
                    framePool: .shared,
                ),
        )
        #expect(
            identity
                != AnimatedNetworkImageContentIdentity(
                    container: firstContainer,
                    prefetchByteLimit: 2,
                    framePool: .shared,
                ),
        )
        #expect(
            identity
                != AnimatedNetworkImageContentIdentity(
                    container: firstContainer,
                    prefetchByteLimit: 1,
                    framePool: ImageAnimationFramePool(),
                ),
        )
    }

    @Test("A poster remains immediately available without ticks")
    func poster() throws {
        let image = try TestImageFactory.platformImage()
        let model = NetworkImagePresentationModel(
            container: ImageContainer(image: image),
            prefetchByteLimit: 16 * 1024 * 1024,
            framePool: .shared,
        )

        model.updatePlayback(isPlayRequested: true, isActive: true)

        #expect(model.image === image)
        #expect(!model.requiresTicks)
    }

    @Test("Animation requires both playback intent and an active scene")
    func playbackPolicy() async throws {
        let poster = try TestImageFactory.platformImage()
        let firstFrame = try TestImageFactory.platformImage(width: 2)
        let frameReader = PresentationAnimationFrameReader(image: firstFrame)
        let animation = try ImageAnimation(frameDurations: [.seconds(1), .seconds(1)], repetition: .infinite) {
            frameReader
        }
        let model = NetworkImagePresentationModel(
            container: ImageContainer(
                image: poster,
                animation: animation,
            ),
            prefetchByteLimit: 0,
            framePool: .shared,
        )

        model.updatePlayback(isPlayRequested: false, isActive: true)
        #expect(await frameReader.requestedIndices.isEmpty)

        model.updatePlayback(isPlayRequested: true, isActive: true)
        await frameReader.frameRequested.wait()

        #expect(await frameReader.requestedIndices == [0])
    }
}

private struct AnimationEntryPointClient: NetworkClient {
    func request(for url: URL) -> NetworkRequest {
        NetworkRequest(identity: .unique()) {
            NetworkResponse(data: Data(), urlResponse: nil)
        }
    }
}

private actor PresentationAnimationFrameReader: ImageFrameReader {
    nonisolated let frameRequested = TestGate()

    private let image: PlatformImage
    private(set) var requestedIndices: [Int] = []

    init(image: PlatformImage) {
        self.image = image
    }

    func frame(at index: Int) async throws -> PlatformImage {
        requestedIndices.append(index)
        await frameRequested.open()
        return image
    }
}
