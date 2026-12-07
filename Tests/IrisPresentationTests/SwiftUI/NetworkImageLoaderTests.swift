//
//  NetworkImageLoaderTests.swift
//  IrisPresentationTests
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics
import Foundation
import Iris
import IrisCache
@testable import IrisPresentation
import IrisTestSupport
import SwiftUI
import Testing

@Suite("SwiftUI network image loader", .timeLimit(.minutes(1)))
@MainActor
struct NetworkImageLoaderTests {
    @Test("Public entry points infer the static Renderer")
    func publicEntryPoints() throws {
        let image = try TestImageFactory.platformImage()
        let pipeline = pipeline(
            client: ImmediatePresentationClient(),
            image: image,
        )
        let request = try presentationRequest()

        let urlView = NetworkImage(request.url, pipeline: pipeline).resizable()
        let requestView = NetworkImage(request: request, pipeline: pipeline)
        _ = urlView
        _ = requestView
    }

    @Test("The rendered image adopts the proposed size only when resizable", arguments: [false, true])
    func imageResizing(isResizable: Bool) throws {
        let image = try TestImageFactory.platformImage(width: 40, height: 20)
        let content = NetworkImagePlatformView(image: image)
            .environment(\.networkImageIsResizable, isResizable)
        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(width: 80, height: 80)

        let result = try #require(renderer.cgImage)
        #expect(result.width == (isResizable ? 80 : 40))
        #expect(result.height == (isResizable ? 80 : 20))
    }

    @Test("A default L1 hit is available before applying the SwiftUI request")
    func initialMemoryHit() async throws {
        let caches = try await DefaultImageCaches()
        let client = FailingOncePresentationClient()
        let pipeline = ImagePipeline(networkClient: client, imageCache: caches.imageCache)
        let request = try presentationRequest()
        let image = try TestImageFactory.platformImage()
        caches.imageCache.insert(ImageContainer(image: image), for: request)

        let loader = NetworkImageLoader(resolution: .resolved(request), pipeline: pipeline)
        #expect(loader.presentation?.container.image === image)

        let differentScale = try ImageRequest(url: request.url, displayScale: 3)
        let miss = NetworkImageLoader(resolution: .resolved(differentScale), pipeline: pipeline)
        #expect(miss.presentation == nil)

        caches.imageCache.removeValue(for: request)
        await loader.apply(.resolved(request), pipeline: pipeline)
        #expect(loader.presentation?.container.image === image)
        #expect(await client.responseCount == 0)
    }

    @Test("Both request forms accept a caller's placeholder and failure views")
    func presentationBuilders() throws {
        let image = try TestImageFactory.platformImage()
        let pipeline = pipeline(client: ImmediatePresentationClient(), image: image)
        let request = try presentationRequest()

        _ = NetworkImage(request.url, pipeline: pipeline, renderer: StaticNetworkImageRenderer()) {
            Image(systemName: "photo")
        } failure: { _, retry in
            if let retry {
                Button("Retry", action: retry)
            } else {
                Text("Cover unavailable")
            }
        }
        _ = NetworkImage(request: request, pipeline: pipeline, renderer: StaticNetworkImageRenderer()) {
            Color.clear
        } failure: { _, _ in
            Text("Cover unavailable")
        }
    }

    @Test("A newer load token rejects an older late result")
    func lateResult() async throws {
        let firstImage = try TestImageFactory.platformImage()
        let secondImage = try TestImageFactory.platformImage(width: 2)
        let firstClient = BlockingPresentationClient()
        let firstPipeline = pipeline(
            client: firstClient,
            image: firstImage,
        )
        let secondPipeline = pipeline(
            client: ImmediatePresentationClient(),
            image: secondImage,
        )
        let request = try presentationRequest()
        let loader = NetworkImageLoader()

        let firstLoad = Task { @MainActor in
            await loader.load(request, pipeline: firstPipeline)
        }
        await firstClient.started.wait()

        await loader.load(request, pipeline: secondPipeline)
        #expect(loader.state == .loaded)
        #expect(loader.presentation?.container.image === secondImage)

        await firstClient.release.open()
        await firstLoad.value

        #expect(loader.state == .loaded)
        #expect(loader.presentation?.container.image === secondImage)
    }

    @Test("Only the current load identity can render a completed result")
    func presentationIdentityGate() async throws {
        let image = try TestImageFactory.platformImage()
        let pipeline = pipeline(
            client: ImmediatePresentationClient(),
            image: image,
        )
        let request = try presentationRequest()
        let loader = NetworkImageLoader()

        await loader.load(request, pipeline: pipeline)
        let presentation = try #require(loader.presentation)
        let current = NetworkImageTaskIdentity.resolved(
            PresentationLoadIdentity(pipeline: pipeline, request: request),
        )
        let replacement = NetworkImageTaskIdentity.resolved(
            PresentationLoadIdentity(
                pipeline: pipeline,
                request: try ImageRequest(
                    url: #require(
                        URL(string: "https://example.test/replacement.png"),
                    ),
                    displayScale: 2,
                ),
            ),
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
            client: ImmediatePresentationClient(),
            image: image,
        )
        let request = try presentationRequest()
        let loader = NetworkImageLoader()
        let releaseOldResolution = TestGate()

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

    @Test("A failure's retry restarts the same request and can only be consumed once")
    func retryFailure() async throws {
        let image = try TestImageFactory.platformImage()
        let client = FailingOncePresentationClient()
        let pipeline = pipeline(client: client, image: image)
        let request = try presentationRequest()
        let loader = NetworkImageLoader()

        await loader.load(request, pipeline: pipeline)
        #expect(loader.state == .failed)
        #expect(loader.presentation == nil)
        let failure = try #require(loader.failure)
        let identity = NetworkImageTaskIdentity.resolved(PresentationLoadIdentity(pipeline: pipeline, request: request))
        #expect(failure.identity == identity)
        #expect(loader.retryIdentifier(for: identity) == nil)
        let retry = try #require(failure.retry)

        loader.requestRetry(retry)
        let attempt = ObjectIdentifier(retry.token)
        #expect(loader.failure == nil)
        #expect(loader.retryIdentifier(for: identity) == attempt)
        #expect(loader.retryIdentifier(for: .none) == nil)
        loader.requestRetry(retry)

        await loader.apply(.resolved(request), pipeline: pipeline)

        #expect(loader.state == .loaded)
        #expect(loader.presentation?.container.image === image)
        #expect(loader.retryIdentifier(for: identity) == attempt)
        #expect(await client.responseCount == 2)
    }

    @Test("An old failure's retry is invalid after replacement or disappearance", arguments: [true, false])
    func invalidatesRetry(replacesRequest: Bool) async throws {
        let image = try TestImageFactory.platformImage()
        let client = FailingOncePresentationClient()
        let pipeline = pipeline(client: client, image: image)
        let loader = NetworkImageLoader()
        await loader.load(try presentationRequest(), pipeline: pipeline)
        let failure = try #require(loader.failure)
        let retry = try #require(failure.retry)

        if replacesRequest {
            let url = try #require(URL(string: "https://example.test/replacement.png"))
            await loader.load(ImageRequest(url: url), pipeline: pipeline)
        } else {
            loader.cancelLoading()
        }
        loader.requestRetry(retry)

        #expect(loader.failure == nil)
        #expect(loader.retryIdentifier(for: failure.identity) == nil)
        #expect(await client.responseCount == (replacesRequest ? 2 : 1))
    }

    @Test("A resolution error supplies failure content without a retry action")
    func resolutionFailure() async throws {
        let client = FailingOncePresentationClient()
        let pipeline = pipeline(client: client, image: try TestImageFactory.platformImage())
        let loader = NetworkImageLoader()

        await loader.apply(.failed(.invalidTargetSize), pipeline: pipeline)

        let failure = try #require(loader.failure)
        #expect(failure.identity == .failed(.invalidTargetSize))
        #expect(failure.error as? PresentationRequestError == .invalidTargetSize)
        #expect(failure.retry == nil)
        #expect(await client.responseCount == 0)
    }

    @Test("A cancelled identity can be executed again")
    func retryCancellation() async throws {
        let image = try TestImageFactory.platformImage()
        let client = BlockingFirstPresentationClient()
        let pipeline = pipeline(client: client, image: image)
        let request = try presentationRequest()
        let loader = NetworkImageLoader()

        let firstLoad = Task { @MainActor in
            await loader.load(request, pipeline: pipeline)
        }
        await client.started.wait()
        loader.cancelLoading()
        #expect(loader.state == .cancelled)

        await loader.load(request, pipeline: pipeline)
        #expect(loader.state == .loaded)
        #expect(loader.presentation?.container.image === image)

        await client.release.open()
        await firstLoad.value
        #expect(loader.state == .loaded)
        #expect(await client.responseCount == 2)
    }

    @Test("Reset clears the complete presentation state")
    func reset() async throws {
        let image = try TestImageFactory.platformImage()
        let pipeline = pipeline(
            client: ImmediatePresentationClient(),
            image: image,
        )
        let loader = NetworkImageLoader()

        await loader.load(try presentationRequest(), pipeline: pipeline)
        #expect(loader.state == .loaded)

        loader.reset()

        #expect(loader.state == .idle)
        #expect(loader.presentation == nil)
        #expect(loader.requestedIdentity == nil)
        #expect(loader.failure == nil)
    }

    private func pipeline(
        client: some NetworkClient,
        image: PlatformImage,
    ) -> ImagePipeline {
        ImagePipeline(
            networkClient: client,
            decoders: [PresentationDecoder(image: image)],
        )
    }

    private func presentationRequest() throws -> ImageRequest {
        try ImageRequest(
            url: #require(URL(string: "https://example.test/presentation.png")),
            displayScale: 2,
        )
    }
}

private struct PresentationDecoder: ImageDecoding {
    let image: PlatformImage

    func decode(
        _ data: Data,
        pixelTarget: PixelSize?,
        displayScale: CGFloat,
    ) -> ImageContainer? {
        ImageContainer(image: image)
    }
}

private struct ImmediatePresentationClient: NetworkClient {
    func request(for url: URL) -> NetworkRequest {
        NetworkRequest(identity: .unique()) {
            NetworkResponse(data: Data([0x01]), urlResponse: nil)
        }
    }
}

private actor BlockingPresentationClient: NetworkClient {
    nonisolated let started = TestGate()
    nonisolated let release = TestGate()

    func request(for url: URL) -> NetworkRequest {
        NetworkRequest(identity: .unique()) { [self] in
            await started.open()
            await release.wait()
            return NetworkResponse(data: Data([0x01]), urlResponse: nil)
        }
    }
}

private actor BlockingFirstPresentationClient: NetworkClient {
    nonisolated let started = TestGate()
    nonisolated let release = TestGate()

    private(set) var responseCount = 0

    func request(for url: URL) -> NetworkRequest {
        NetworkRequest(identity: .unique()) { [self] in
            try await response()
        }
    }

    private func response() async throws -> NetworkResponse {
        responseCount += 1
        if responseCount == 1 {
            await started.open()
            await release.wait()
        }
        return NetworkResponse(data: Data([0x01]), urlResponse: nil)
    }
}

private actor FailingOncePresentationClient: NetworkClient {
    private(set) var responseCount = 0

    func request(for url: URL) -> NetworkRequest {
        NetworkRequest(identity: .unique()) { [self] in
            try await response()
        }
    }

    private func response() throws -> NetworkResponse {
        responseCount += 1
        if responseCount == 1 {
            throw PresentationClientError.expectedFailure
        }
        return NetworkResponse(data: Data([0x01]), urlResponse: nil)
    }
}

private enum PresentationClientError: Error {
    case expectedFailure
}
