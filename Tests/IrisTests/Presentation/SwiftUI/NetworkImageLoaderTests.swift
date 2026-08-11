//
//  NetworkImageLoaderTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/10.
//

import CoreGraphics
import Foundation
import Iris
@testable import IrisPresentation
import Testing

@Suite("SwiftUI network image loader", .timeLimit(.minutes(1)))
@MainActor
struct NetworkImageLoaderTests {
    @Test("Public entry points infer static and animated Renderers")
    func publicEntryPoints() throws {
        let image = try TestImageFactory.platformImage()
        let pipeline = pipeline(
            provider: ImmediatePresentationProvider(),
            image: image
        )
        let request = try presentationRequest()

        let urlView = NetworkImage(request.url, pipeline: pipeline)
        let requestView = NetworkImage(request: request, pipeline: pipeline)
        let animatedView = NetworkImage(
            request.url,
            pipeline: pipeline,
            renderer: AnimatedNetworkImageRenderer()
        )

        _ = urlView
        _ = requestView
        _ = animatedView
    }

    @Test("A newer load token rejects an older late result")
    func lateResult() async throws {
        let firstImage = try TestImageFactory.platformImage()
        let secondImage = try TestImageFactory.platformImage(width: 2)
        let firstProvider = BlockingPresentationProvider()
        let firstPipeline = pipeline(
            provider: firstProvider,
            image: firstImage
        )
        let secondPipeline = pipeline(
            provider: ImmediatePresentationProvider(),
            image: secondImage
        )
        let request = try presentationRequest()
        let loader = NetworkImageLoader()

        let firstLoad = Task { @MainActor in
            await loader.load(request, pipeline: firstPipeline)
        }
        await firstProvider.started.wait()

        await loader.load(request, pipeline: secondPipeline)
        #expect(loader.state == .loaded)
        #expect(loader.presentation?.container.image === secondImage)

        await firstProvider.release.open()
        await firstLoad.value

        #expect(loader.state == .loaded)
        #expect(loader.presentation?.container.image === secondImage)
    }

    @Test("Only the current load identity can render a completed result")
    func presentationIdentityGate() async throws {
        let image = try TestImageFactory.platformImage()
        let pipeline = pipeline(
            provider: ImmediatePresentationProvider(),
            image: image
        )
        let request = try presentationRequest()
        let loader = NetworkImageLoader()

        await loader.load(request, pipeline: pipeline)
        let presentation = try #require(loader.presentation)
        let current = NetworkImageTaskIdentity.resolved(
            PresentationLoadIdentity(pipeline: pipeline, request: request)
        )
        let replacement = NetworkImageTaskIdentity.resolved(
            PresentationLoadIdentity(
                pipeline: pipeline,
                request: try ImageRequest(
                    url: #require(
                        URL(string: "https://example.test/replacement.png")
                    ),
                    displayScale: 2
                )
            )
        )

        #expect(current.authorizes(presentation.loadIdentity))
        #expect(!replacement.authorizes(presentation.loadIdentity))
        #expect(!NetworkImageTaskIdentity.none.authorizes(presentation.loadIdentity))
        #expect(!NetworkImageTaskIdentity.deferred.authorizes(presentation.loadIdentity))
    }

    @Test("A cancelled old resolution cannot clear a newer result")
    func cancelledResolution() async throws {
        let image = try TestImageFactory.platformImage()
        let pipeline = pipeline(
            provider: ImmediatePresentationProvider(),
            image: image
        )
        let request = try presentationRequest()
        let loader = NetworkImageLoader()
        let releaseOldResolution = PresentationTestGate()

        let oldResolution = Task { @MainActor in
            await releaseOldResolution.wait()
            await loader.apply(.none, pipeline: pipeline)
        }
        oldResolution.cancel()

        await loader.load(request, pipeline: pipeline)
        await releaseOldResolution.open()
        await oldResolution.value

        #expect(loader.state == .loaded)
        #expect(loader.presentation?.container.image === image)
    }

    @Test("A failed identity can be executed again")
    func retryFailure() async throws {
        let image = try TestImageFactory.platformImage()
        let provider = FailingOncePresentationProvider()
        let pipeline = pipeline(provider: provider, image: image)
        let request = try presentationRequest()
        let loader = NetworkImageLoader()

        await loader.load(request, pipeline: pipeline)
        #expect(loader.state == .failed)
        #expect(loader.presentation == nil)

        await loader.load(request, pipeline: pipeline)

        #expect(loader.state == .loaded)
        #expect(loader.presentation?.container.image === image)
        #expect(await provider.responseCount == 2)
    }

    @Test("A cancelled identity can be executed again")
    func retryCancellation() async throws {
        let image = try TestImageFactory.platformImage()
        let provider = BlockingFirstPresentationProvider()
        let pipeline = pipeline(provider: provider, image: image)
        let request = try presentationRequest()
        let loader = NetworkImageLoader()

        let firstLoad = Task { @MainActor in
            await loader.load(request, pipeline: pipeline)
        }
        await provider.started.wait()
        loader.cancelLoading()
        #expect(loader.state == .cancelled)

        await loader.load(request, pipeline: pipeline)
        #expect(loader.state == .loaded)
        #expect(loader.presentation?.container.image === image)

        await provider.release.open()
        await firstLoad.value
        #expect(loader.state == .loaded)
        #expect(await provider.responseCount == 2)
    }

    @Test("Reset clears the complete presentation state")
    func reset() async throws {
        let image = try TestImageFactory.platformImage()
        let pipeline = pipeline(
            provider: ImmediatePresentationProvider(),
            image: image
        )
        let loader = NetworkImageLoader()

        await loader.load(try presentationRequest(), pipeline: pipeline)
        #expect(loader.state == .loaded)

        loader.reset()

        #expect(loader.state == .idle)
        #expect(loader.presentation == nil)
        #expect(loader.requestedIdentity == nil)
        #expect(loader.lastError == nil)
        #expect(loader.resolutionError == nil)
    }

    private func pipeline(
        provider: some ImageNetworkProvider,
        image: PlatformImage
    ) -> ImagePipeline {
        ImagePipeline(
            networkProvider: provider,
            decoders: [PresentationDecoder(image: image)]
        )
    }

    private func presentationRequest() throws -> ImageRequest {
        try ImageRequest(
            url: #require(URL(string: "https://example.test/presentation.png")),
            displayScale: 2
        )
    }
}

@Suite("SwiftUI animated presentation model")
@MainActor
struct NetworkImagePresentationModelTests {
    @Test("Animated content identity follows image, Source, and prefetch policy")
    func contentIdentity() throws {
        let image = try TestImageFactory.platformImage()
        let firstSource = try AnyImageAnimationSource(
            PresentationAnimationSource(
                session: PresentationAnimationSession(image: image)
            )
        )
        let replacementSource = try AnyImageAnimationSource(
            PresentationAnimationSource(
                session: PresentationAnimationSession(image: image)
            )
        )
        let firstContainer = ImageContainer(
            image: image,
            animation: .animated(firstSource)
        )
        let firstCopy = firstContainer
        let replacement = ImageContainer(
            image: image,
            animation: .animated(replacementSource)
        )

        let identity = AnimatedNetworkImageContentIdentity(
            container: firstContainer,
            prefetchByteLimit: 1
        )

        #expect(
            identity
                == AnimatedNetworkImageContentIdentity(
                    container: firstCopy,
                    prefetchByteLimit: 1
                )
        )
        #expect(
            identity
                != AnimatedNetworkImageContentIdentity(
                    container: replacement,
                    prefetchByteLimit: 1
                )
        )
        #expect(
            identity
                != AnimatedNetworkImageContentIdentity(
                    container: firstContainer,
                    prefetchByteLimit: 2
                )
        )
    }

    @Test("A poster remains immediately available without ticks")
    func poster() throws {
        let image = try TestImageFactory.platformImage()
        let model = NetworkImagePresentationModel(
            container: ImageContainer(image: image, animation: .poster),
            prefetchByteLimit: 16 * 1024 * 1024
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
            PresentationAnimationSource(session: session)
        )
        let model = NetworkImagePresentationModel(
            container: ImageContainer(
                image: poster,
                animation: .animated(source)
            ),
            prefetchByteLimit: 0
        )

        model.updatePlayback(isPlayRequested: false, isActive: true)
        #expect(await session.requestedIndices.isEmpty)

        model.updatePlayback(isPlayRequested: true, isActive: true)
        await session.frameRequested.wait()

        #expect(await session.requestedIndices == [0])
    }
}

private struct PresentationDecoder: ImageDecoding {
    let image: PlatformImage

    func decode(
        _ data: Data,
        pixelTarget: PixelSize?,
        displayScale: CGFloat
    ) -> ImageContainer? {
        ImageContainer(image: image, animation: .poster)
    }
}

private struct ImmediatePresentationProvider: ImageNetworkProvider {
    func request(for url: URL) -> ImageNetworkRequest {
        ImageNetworkRequest(identity: .unique()) {
            ImageNetworkResponse(data: Data([0x01]), urlResponse: nil)
        }
    }
}

private actor BlockingPresentationProvider: ImageNetworkProvider {
    nonisolated let started = PresentationTestGate()
    nonisolated let release = PresentationTestGate()

    func request(for url: URL) -> ImageNetworkRequest {
        ImageNetworkRequest(identity: .unique()) { [self] in
            await started.open()
            await release.wait()
            return ImageNetworkResponse(data: Data([0x01]), urlResponse: nil)
        }
    }
}

private actor BlockingFirstPresentationProvider: ImageNetworkProvider {
    nonisolated let started = PresentationTestGate()
    nonisolated let release = PresentationTestGate()

    private(set) var responseCount = 0

    func request(for url: URL) -> ImageNetworkRequest {
        ImageNetworkRequest(identity: .unique()) { [self] in
            try await response()
        }
    }

    private func response() async throws -> ImageNetworkResponse {
        responseCount += 1
        if responseCount == 1 {
            await started.open()
            await release.wait()
        }
        return ImageNetworkResponse(data: Data([0x01]), urlResponse: nil)
    }
}

private actor FailingOncePresentationProvider: ImageNetworkProvider {
    private(set) var responseCount = 0

    func request(for url: URL) -> ImageNetworkRequest {
        ImageNetworkRequest(identity: .unique()) { [self] in
            try await response()
        }
    }

    private func response() throws -> ImageNetworkResponse {
        responseCount += 1
        if responseCount == 1 {
            throw PresentationProviderError.expectedFailure
        }
        return ImageNetworkResponse(data: Data([0x01]), urlResponse: nil)
    }
}

private enum PresentationProviderError: Error {
    case expectedFailure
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
    nonisolated let frameRequested = PresentationTestGate()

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

private actor PresentationTestGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        guard !isOpen else { return }
        isOpen = true
        let waiters = waiters
        self.waiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            if isOpen {
                continuation.resume()
            } else {
                waiters.append(continuation)
            }
        }
    }
}
