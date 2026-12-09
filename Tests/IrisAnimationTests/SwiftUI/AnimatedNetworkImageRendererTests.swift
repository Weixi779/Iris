//
//  AnimatedNetworkImageRendererTests.swift
//  IrisAnimationTests
//
//  Created by weixi on 2026/8/11.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
@testable import Iris
@testable import IrisAnimation
import IrisCache
@testable import IrisPresentation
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
        let view = NetworkImage(
            request: request,
            pipeline: pipeline,
            renderer: AnimatedNetworkImageRenderer(pipeline: pipeline),
        ).resizable()

        _ = view
    }

    @Test("Default animated renderers share within a Pipeline and reclaim frames independently")
    func defaultRenderersUsePipelineFramePools() async throws {
        let frame = try TestImageFactory.platformImage()
        let cost = try #require(frame.rasterByteCount)
        let configuration = try ImageMemoryConfiguration(
            total: .bytes(4 * cost),
            animationFrames: .bytes(2 * cost),
        )
        let firstBudget = ImageMemoryBudget(configuration: configuration, isInBackground: false)
        let secondBudget = ImageMemoryBudget(configuration: configuration, isInBackground: false)
        let firstCache = try ImageCache(memory: firstBudget)
        let secondCache = try ImageCache(memory: secondBudget)
        let client = AnimationEntryPointClient()
        let first = ImagePipeline(networkClient: client, imageCache: firstCache)
        let second = ImagePipeline(networkClient: client, imageCache: secondCache)
        let firstRenderer = AnimatedNetworkImageRenderer(pipeline: first)
        let secondRenderer = AnimatedNetworkImageRenderer(pipeline: second)
        let firstPool = firstRenderer.framePool
        let secondPool = secondRenderer.framePool

        #expect(AnimatedNetworkImageRenderer(pipeline: first).framePool === firstPool)
        #expect(firstPool !== secondPool)
        #if canImport(UIKit) && !os(watchOS)
        #expect(AnimatedImageViewRenderer(pipeline: first).framePool === firstPool)
        #expect(AnimatedImageViewRenderer(pipeline: second).framePool === secondPool)
        #endif

        let reader = PresentationAnimationFrameReader(image: frame)
        var animation = try ImageAnimation(
            frameDurations: [.seconds(1), .seconds(1)],
            repetition: .infinite,
            estimatedDecodedByteCount: { _ in cost },
        ) { reader }
        animation.sharesDecodedFrames = true
        // Using the same source in both pools exposes accidental cross-Pipeline frame reuse.
        let firstPlayback = try #require(firstPool.join(animation))
        let secondPlayback = try #require(secondPool.join(animation))
        defer {
            firstPool.leave(firstPlayback)
            secondPool.leave(secondPlayback)
        }

        _ = try await firstPool.frame(at: 0, for: firstPlayback, using: reader)
        #expect(firstPool.retainedByteCount == cost)
        #expect(secondPool.retainedByteCount == 0)
        _ = try await secondPool.frame(at: 0, for: secondPlayback, using: reader)
        #expect(await reader.requestedIndices == [0, 0])

        let request = try ImageRequest(url: #require(URL(string: "https://example.test/poster.png")), displayScale: 2)
        firstCache.insert(ImageContainer(image: frame), for: request)
        secondCache.insert(ImageContainer(image: frame), for: request)
        try #require(firstCache.value(for: request) != nil)
        try #require(secondCache.value(for: request) != nil)

        firstBudget.handle(.warning)
        #expect(firstPool.retainedByteCount == 0)
        #expect(secondPool.retainedByteCount == cost)
        #expect(firstCache.value(for: request) == nil)
        #expect(secondCache.value(for: request)?.image === frame)
        _ = try await secondPool.frame(at: 0, for: secondPlayback, using: reader)
        #expect(await reader.requestedIndices == [0, 0])
        withExtendedLifetime(animation) {}
    }

    @Test("Image hosts bind the animated renderer to the Pipeline they load from")
    func hostsUseTheirOwnPipeline() {
        let client = AnimationEntryPointClient()
        let rendererPipeline = ImagePipeline(networkClient: client)
        let hostPipeline = ImagePipeline(networkClient: client)
        let swiftUIRenderer = AnimatedNetworkImageRenderer(pipeline: rendererPipeline, playsAnimation: false)
        let swiftUI = NetworkImage(request: nil, pipeline: hostPipeline, renderer: swiftUIRenderer)

        #expect(swiftUI.renderer.framePool === hostPipeline.animationFramePool)
        #expect(!swiftUI.renderer.playsAnimation)
        #expect(swiftUIRenderer.framePool === rendererPipeline.animationFramePool)

        #if canImport(UIKit) && !os(watchOS)
        let uiKitRenderer = AnimatedImageViewRenderer(pipeline: rendererPipeline, playsAnimation: false)
        let uiKit = NetworkImageView(pipeline: hostPipeline, renderer: uiKitRenderer)
        withExtendedLifetime(uiKit) {
            #expect(uiKitRenderer.framePool === hostPipeline.animationFramePool)
            #expect(!uiKitRenderer.playsAnimation)
        }
        #endif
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

        let framePool = ImageAnimationFramePool()
        let identity = AnimatedNetworkImageContentIdentity(
            container: firstContainer,
            prefetchByteLimit: 1,
            framePool: framePool,
        )

        #expect(
            identity
                == AnimatedNetworkImageContentIdentity(
                    container: firstCopy,
                    prefetchByteLimit: 1,
                    framePool: framePool,
                ),
        )
        #expect(
            identity
                != AnimatedNetworkImageContentIdentity(
                    container: replacement,
                    prefetchByteLimit: 1,
                    framePool: framePool,
                ),
        )
        #expect(
            identity
                != AnimatedNetworkImageContentIdentity(
                    container: firstContainer,
                    prefetchByteLimit: 2,
                    framePool: framePool,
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
            framePool: ImageAnimationFramePool(),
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
            framePool: ImageAnimationFramePool(),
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
