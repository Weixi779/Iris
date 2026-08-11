//
//  NetworkImageViewTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/10.
//

#if canImport(UIKit) && !os(watchOS)
import Foundation
import Iris
@testable import IrisPresentation
import Testing
import UIKit

@MainActor
@Suite("UIKit network image view", .timeLimit(.minutes(1)))
struct NetworkImageViewTests {
    @Test("A resolved request renders through the public view entry")
    func resolvedRequestRenders() async throws {
        let expectedImage = try TestImageFactory.platformImage(width: 2, height: 1)
        let gate = ResponseGate()
        await gate.succeed(with: Data([0x01]))
        let provider = RoutingPresentationProvider(gates: [TestURL.first: gate])
        let renderer = RecordingImageViewRenderer()
        let view = NetworkImageView(
            pipeline: presentationPipeline(
                provider: provider,
                containers: [
                    0x01: ImageContainer(
                        image: expectedImage,
                        animation: .poster
                    ),
                ]
            ),
            renderer: renderer
        )
        let request = try ImageRequest(
            url: TestURL.first,
            displayScale: 2
        )

        view.setImage(request)
        let rendered = await renderer.nextDisplay()

        #expect(rendered.image === expectedImage)
        #expect(await provider.requestCount == 1)
    }

    @Test("Equal loading requests remain idempotent")
    func equalLoadingRequestsDoNotRestart() async throws {
        let image = try TestImageFactory.platformImage()
        let gate = ResponseGate()
        let provider = RoutingPresentationProvider(gates: [TestURL.first: gate])
        let renderer = RecordingImageViewRenderer()
        let view = NetworkImageView(
            pipeline: presentationPipeline(
                provider: provider,
                containers: [
                    0x01: ImageContainer(image: image, animation: .poster),
                ]
            ),
            renderer: renderer
        )
        let request = try ImageRequest(
            url: TestURL.first,
            displayScale: 1
        )

        view.setImage(request)
        await gate.waitUntilStarted()
        view.setImage(request)
        await gate.succeed(with: Data([0x01]))
        _ = await renderer.nextDisplay()

        #expect(await provider.requestCount == 1)
    }

    @Test("A replacement rejects the old request's late result")
    func replacementRejectsLateResult() async throws {
        let firstImage = try TestImageFactory.platformImage(width: 1, height: 1)
        let secondImage = try TestImageFactory.platformImage(width: 2, height: 1)
        let firstGate = ResponseGate()
        let secondGate = ResponseGate()
        let provider = RoutingPresentationProvider(
            gates: [
                TestURL.first: firstGate,
                TestURL.second: secondGate,
            ]
        )
        let renderer = RecordingImageViewRenderer()
        let view = NetworkImageView(
            pipeline: presentationPipeline(
                provider: provider,
                containers: [
                    0x01: ImageContainer(image: firstImage, animation: .poster),
                    0x02: ImageContainer(image: secondImage, animation: .poster),
                ]
            ),
            renderer: renderer
        )
        let firstRequest = try ImageRequest(
            url: TestURL.first,
            displayScale: 1
        )
        let secondRequest = try ImageRequest(
            url: TestURL.second,
            displayScale: 1
        )

        view.setImage(firstRequest)
        await firstGate.waitUntilStarted()
        view.setImage(secondRequest)
        await secondGate.waitUntilStarted()
        await secondGate.succeed(with: Data([0x02]))

        let rendered = await renderer.nextDisplay()
        #expect(rendered.image === secondImage)

        await firstGate.succeed(with: Data([0x01]))
        await firstGate.waitUntilCompleted()
        await Task.yield()

        #expect(renderer.displayedContainers.count == 1)
        #expect(renderer.displayedContainers.last?.image === secondImage)
    }

    @Test("Cancellation permits the same resolved request to restart")
    func cancellationPermitsRestart() async throws {
        let image = try TestImageFactory.platformImage()
        let gate = ResponseGate()
        let provider = RoutingPresentationProvider(gates: [TestURL.first: gate])
        let renderer = RecordingImageViewRenderer()
        let view = NetworkImageView(
            pipeline: presentationPipeline(
                provider: provider,
                containers: [
                    0x01: ImageContainer(image: image, animation: .poster),
                ]
            ),
            renderer: renderer
        )
        let request = try ImageRequest(
            url: TestURL.first,
            displayScale: 1
        )

        view.setImage(request)
        await gate.waitUntilStarted()
        view.cancelImageRequest()
        await gate.succeed(with: Data([0x01]))
        await gate.waitUntilCompleted()
        await Task.yield()
        #expect(renderer.displayedContainers.isEmpty)

        view.setImage(request)
        let rendered = await renderer.nextDisplay()

        #expect(rendered.image === image)
        #expect(await provider.requestCount == 2)
    }

    @Test("The URL convenience resolves a point target from view traits")
    func urlConvenienceResolvesDisplayScale() async throws {
        let image = try TestImageFactory.platformImage()
        let gate = ResponseGate()
        await gate.succeed(with: Data([0x01]))
        let provider = RoutingPresentationProvider(gates: [TestURL.first: gate])
        let decoder = RecordingPresentationDecoder(
            container: ImageContainer(image: image, animation: .poster)
        )
        let renderer = RecordingImageViewRenderer()
        let pipeline = ImagePipeline(
            networkProvider: provider,
            decoders: [decoder]
        )
        let view = NetworkImageView(pipeline: pipeline, renderer: renderer)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.addSubview(view)
        let target = CGSize(width: 24, height: 16)
        let expectedScale = view.traitCollection.displayScale

        view.setImage(with: TestURL.first, target: target)
        _ = await renderer.nextDisplay()

        let input = try #require(await decoder.lastInput)
        let expectedPixelTarget = try PixelSize(
            width: UInt64((target.width * expectedScale).rounded(.up)),
            height: UInt64((target.height * expectedScale).rounded(.up))
        )
        #expect(input.pixelTarget == expectedPixelTarget)
        #expect(input.displayScale == expectedScale)
    }

    @Test("An invalid URL target clears presentation without touching the Provider")
    func invalidURLTargetDoesNotLoad() async throws {
        let gate = ResponseGate()
        await gate.succeed(with: Data([0x01]))
        let provider = RoutingPresentationProvider(gates: [TestURL.first: gate])
        let renderer = RecordingImageViewRenderer()
        let view = NetworkImageView(
            pipeline: presentationPipeline(provider: provider, containers: [:]),
            renderer: renderer
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.addSubview(view)

        view.setImage(with: TestURL.first, target: .zero)
        await Task.yield()

        #expect(await provider.requestCount == 0)
        #expect(renderer.resetCount == 1)
        #expect(renderer.displayedContainers.isEmpty)
    }

    @Test("A detached URL intent waits for a concrete window scale")
    func detachedURLIntentIsDeferred() async throws {
        let image = try TestImageFactory.platformImage()
        let gate = ResponseGate()
        await gate.succeed(with: Data([0x01]))
        let provider = RoutingPresentationProvider(gates: [TestURL.first: gate])
        let renderer = RecordingImageViewRenderer()
        let view = NetworkImageView(
            pipeline: presentationPipeline(
                provider: provider,
                containers: [
                    0x01: ImageContainer(image: image, animation: .poster),
                ]
            ),
            renderer: renderer
        )

        view.setImage(with: TestURL.first)
        await Task.yield()

        #expect(await provider.requestCount == 0)
        #expect(renderer.displayedImage == nil)

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.addSubview(view)
        let rendered = await renderer.nextDisplay()

        #expect(rendered.image === image)
        #expect(await provider.requestCount == 1)
    }

    @Test("Detaching pauses presentation without clearing a loaded image")
    func detachPreservesLoadedImage() async throws {
        let image = try TestImageFactory.platformImage()
        let gate = ResponseGate()
        await gate.succeed(with: Data([0x01]))
        let provider = RoutingPresentationProvider(gates: [TestURL.first: gate])
        let renderer = RecordingImageViewRenderer()
        let view = NetworkImageView(
            pipeline: presentationPipeline(
                provider: provider,
                containers: [
                    0x01: ImageContainer(image: image, animation: .poster),
                ]
            ),
            renderer: renderer
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.addSubview(view)

        view.setImage(with: TestURL.first)
        _ = await renderer.nextDisplay()
        let resetCount = renderer.resetCount

        view.removeFromSuperview()

        #expect(renderer.displayedImage === image)
        #expect(renderer.resetCount == resetCount)
        #expect(!renderer.isActive)
    }

    @Test("Reset clears the displayed image and request identity")
    func resetClearsPresentation() async throws {
        let image = try TestImageFactory.platformImage()
        let gate = ResponseGate()
        await gate.succeed(with: Data([0x01]))
        let provider = RoutingPresentationProvider(gates: [TestURL.first: gate])
        let renderer = RecordingImageViewRenderer()
        let view = NetworkImageView(
            pipeline: presentationPipeline(
                provider: provider,
                containers: [
                    0x01: ImageContainer(image: image, animation: .poster),
                ]
            ),
            renderer: renderer
        )
        let request = try ImageRequest(
            url: TestURL.first,
            displayScale: 1
        )

        view.setImage(request)
        _ = await renderer.nextDisplay()
        view.reset()

        #expect(renderer.displayedImage == nil)
        #expect(renderer.resetCount == 2)
    }

    private func presentationPipeline(
        provider: some ImageNetworkProvider,
        containers: [UInt8: ImageContainer]
    ) -> ImagePipeline {
        ImagePipeline(
            networkProvider: provider,
            decoders: [BytePresentationDecoder(containers: containers)]
        )
    }
}

@MainActor
private final class RecordingImageViewRenderer: ImageViewRendering {
    let view = UIView()

    var contentView: UIView {
        view
    }

    private(set) var displayedContainers: [ImageContainer] = []
    private(set) var displayedImage: PlatformImage?
    private(set) var resetCount = 0
    private(set) var isActive = false

    private var pendingContainers: [ImageContainer] = []
    private var displayContinuation: CheckedContinuation<ImageContainer, Never>?

    func display(_ container: ImageContainer) {
        displayedContainers.append(container)
        displayedImage = container.image
        if let displayContinuation {
            self.displayContinuation = nil
            displayContinuation.resume(returning: container)
        } else {
            pendingContainers.append(container)
        }
    }

    func reset() {
        resetCount += 1
        displayedImage = nil
    }

    func setActive(_ isActive: Bool) {
        self.isActive = isActive
    }

    func nextDisplay() async -> ImageContainer {
        if !pendingContainers.isEmpty {
            return pendingContainers.removeFirst()
        }
        return await withCheckedContinuation { continuation in
            displayContinuation = continuation
        }
    }
}

private actor RoutingPresentationProvider: ImageNetworkProvider {
    let gates: [URL: ResponseGate]
    private(set) var requestCount = 0

    init(gates: [URL: ResponseGate]) {
        self.gates = gates
    }

    func request(for url: URL) throws -> ImageNetworkRequest {
        requestCount += 1
        guard let gate = gates[url] else {
            throw PresentationTestError.missingResponse
        }
        return ImageNetworkRequest(identity: .unique()) {
            try await gate.response()
        }
    }
}

private actor ResponseGate {
    private var didStart = false
    private var didComplete = false
    private var outcome: Result<ImageNetworkResponse, PresentationTestError>?
    private var responseContinuation: CheckedContinuation<
        Result<ImageNetworkResponse, PresentationTestError>,
        Never
    >?
    private var startContinuations: [CheckedContinuation<Void, Never>] = []
    private var completionContinuations: [CheckedContinuation<Void, Never>] = []

    func response() async throws -> ImageNetworkResponse {
        didStart = true
        let starts = startContinuations
        startContinuations.removeAll()
        for continuation in starts {
            continuation.resume()
        }

        let result: Result<ImageNetworkResponse, PresentationTestError>
        if let outcome {
            result = outcome
        } else {
            result = await withCheckedContinuation { continuation in
                responseContinuation = continuation
            }
        }

        didComplete = true
        let completions = completionContinuations
        completionContinuations.removeAll()
        for continuation in completions {
            continuation.resume()
        }
        return try result.get()
    }

    func succeed(with data: Data) {
        finish(
            with: .success(
                ImageNetworkResponse(data: data, urlResponse: nil)
            )
        )
    }

    func waitUntilStarted() async {
        guard !didStart else { return }
        await withCheckedContinuation { continuation in
            startContinuations.append(continuation)
        }
    }

    func waitUntilCompleted() async {
        guard !didComplete else { return }
        await withCheckedContinuation { continuation in
            completionContinuations.append(continuation)
        }
    }

    private func finish(
        with outcome: Result<ImageNetworkResponse, PresentationTestError>
    ) {
        guard case nil = self.outcome else { return }
        self.outcome = outcome
        responseContinuation?.resume(returning: outcome)
        responseContinuation = nil
    }
}

private struct BytePresentationDecoder: ImageDecoding {
    let containers: [UInt8: ImageContainer]

    func decode(
        _ data: Data,
        pixelTarget: PixelSize?,
        displayScale: CGFloat
    ) -> ImageContainer? {
        guard let byte = data.first else { return nil }
        return containers[byte]
    }
}

private actor RecordingPresentationDecoder: ImageDecoding {
    struct Input: Equatable, Sendable {
        let pixelTarget: PixelSize?
        let displayScale: CGFloat
    }

    let container: ImageContainer
    private(set) var lastInput: Input?

    init(container: ImageContainer) {
        self.container = container
    }

    func decode(
        _ data: Data,
        pixelTarget: PixelSize?,
        displayScale: CGFloat
    ) -> ImageContainer? {
        lastInput = Input(
            pixelTarget: pixelTarget,
            displayScale: displayScale
        )
        return container
    }
}

private enum PresentationTestError: Error {
    case missingResponse
}

private enum TestURL {
    static let first = URL(string: "https://example.com/first.png")!
    static let second = URL(string: "https://example.com/second.png")!
}
#endif
