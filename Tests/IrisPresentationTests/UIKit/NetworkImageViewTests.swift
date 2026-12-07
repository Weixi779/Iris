//
//  NetworkImageViewTests.swift
//  IrisPresentationTests
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

#if canImport(UIKit) && !os(watchOS)
import Foundation
import Iris
import IrisCache
@testable import IrisPresentation
import IrisTestSupport
import Testing
import UIKit

@MainActor
@Suite("UIKit network image view", .timeLimit(.minutes(1)))
struct NetworkImageViewTests {
    @Test("The host content mode applies to the rendered image, leaving the placeholder's mode alone")
    func forwardsContentMode() throws {
        let pipeline = ImagePipeline(networkClient: RoutingPresentationClient(gates: [:]))
        let placeholder = UIImageView()
        placeholder.contentMode = .center
        let view = NetworkImageView(pipeline: pipeline, renderer: StaticImageViewRenderer(), placeholderView: placeholder)
        let imageView = try #require(view.subviews.first as? UIImageView)

        view.contentMode = .scaleAspectFill

        #expect(imageView.contentMode == .scaleAspectFill)
        #expect(placeholder.contentMode == .center)
    }

    @Test("A default L1 hit displays before binding returns")
    func immediateMemoryHit() async throws {
        let caches = try await DefaultImageCaches()
        let client = RoutingPresentationClient(gates: [:])
        let pipeline = ImagePipeline(networkClient: client, imageCache: caches.imageCache)
        let request = ImageRequest(url: TestURL.first)
        let image = try TestImageFactory.platformImage()
        caches.imageCache.insert(ImageContainer(image: image), for: request)
        let renderer = RecordingImageViewRenderer()
        let placeholder = UIView()
        let view = NetworkImageView(pipeline: pipeline, renderer: renderer, placeholderView: placeholder)

        view.setImage(request)

        #expect(renderer.displayedImage === image)
        #expect(placeholder.superview == nil)
        #expect(await client.requestCount == 0)
    }

    @Test("An asynchronous load sees an L1 result inserted after the first lookup missed")
    func memoryWriteAfterInitialMiss() async throws {
        let caches = try await DefaultImageCaches()
        let client = RoutingPresentationClient(gates: [:])
        let pipeline = ImagePipeline(networkClient: client, imageCache: caches.imageCache)
        let request = ImageRequest(url: TestURL.first)
        let image = try TestImageFactory.platformImage()
        let renderer = RecordingImageViewRenderer()
        let placeholder = UIView()
        let view = NetworkImageView(pipeline: pipeline, renderer: renderer, placeholderView: placeholder)

        view.setImage(request)
        #expect(placeholder.superview === view)
        #expect(renderer.displayedImage == nil)
        caches.imageCache.insert(ImageContainer(image: image), for: request)

        let rendered = await renderer.nextDisplay()
        #expect(rendered.image === image)
        #expect(placeholder.superview == nil)
        #expect(await client.requestCount == 0)
    }

    @Test("The default renderer accepts placeholder and failure views")
    func defaultRendererPresentationViews() {
        let client = RoutingPresentationClient(gates: [:])
        let placeholder = UIView()
        let failureView = UIView()
        let view = NetworkImageView(
            pipeline: presentationPipeline(client: client, containers: [:]),
            placeholderView: placeholder,
        ) { _, _ in failureView }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.addSubview(view)

        #expect(placeholder.superview === view)
        view.setImage(with: TestURL.first, target: .zero)
        #expect(placeholder.superview == nil)
        #expect(failureView.superview === view)
    }

    @Test("A resolved request renders through the public view entry")
    func resolvedRequestRenders() async throws {
        let expectedImage = try TestImageFactory.platformImage(width: 2, height: 1)
        let gate = ResponseGate()
        await gate.succeed(with: Data([0x01]))
        let client = RoutingPresentationClient(gates: [TestURL.first: gate])
        let renderer = RecordingImageViewRenderer()
        let view = NetworkImageView(
            pipeline: presentationPipeline(
                client: client,
                containers: [
                    0x01: ImageContainer(
                        image: expectedImage,
                    ),
                ],
            ),
            renderer: renderer,
        )
        let request = try ImageRequest(
            url: TestURL.first,
            displayScale: 2,
        )

        view.setImage(request)
        let rendered = await renderer.nextDisplay()

        #expect(rendered.image === expectedImage)
        #expect(await client.requestCount == 1)
    }

    @Test("Equal loading requests remain idempotent")
    func equalLoadingRequestsDoNotRestart() async throws {
        let image = try TestImageFactory.platformImage()
        let gate = ResponseGate()
        let client = RoutingPresentationClient(gates: [TestURL.first: gate])
        let renderer = RecordingImageViewRenderer()
        let view = NetworkImageView(
            pipeline: presentationPipeline(
                client: client,
                containers: [
                    0x01: ImageContainer(image: image),
                ],
            ),
            renderer: renderer,
        )
        let request = try ImageRequest(
            url: TestURL.first,
            displayScale: 1,
        )

        view.setImage(request)
        await gate.waitUntilStarted()
        view.setImage(request)
        await gate.succeed(with: Data([0x01]))
        _ = await renderer.nextDisplay()

        #expect(await client.requestCount == 1)
    }

    @Test("A replacement rejects an old success or failure", arguments: [true, false])
    func replacementRejectsLateResult(oldRequestSucceeds: Bool) async throws {
        let firstImage = try TestImageFactory.platformImage(width: 1, height: 1)
        let secondImage = try TestImageFactory.platformImage(width: 2, height: 1)
        let firstGate = ResponseGate()
        let secondGate = ResponseGate()
        let client = RoutingPresentationClient(
            gates: [
                TestURL.first: firstGate,
                TestURL.second: secondGate,
            ],
        )
        let renderer = RecordingImageViewRenderer()
        var failureCount = 0
        let view = NetworkImageView(
            pipeline: presentationPipeline(
                client: client,
                containers: [
                    0x01: ImageContainer(image: firstImage),
                    0x02: ImageContainer(image: secondImage),
                ],
            ),
            renderer: renderer,
            placeholderView: nil,
        ) { _, _ in
            failureCount += 1
            return UIView()
        }
        let firstRequest = try ImageRequest(
            url: TestURL.first,
            displayScale: 1,
        )
        let secondRequest = try ImageRequest(
            url: TestURL.second,
            displayScale: 1,
        )

        view.setImage(firstRequest)
        await firstGate.waitUntilStarted()
        view.setImage(secondRequest)
        await secondGate.waitUntilStarted()
        await secondGate.succeed(with: Data([0x02]))

        let rendered = await renderer.nextDisplay()
        #expect(rendered.image === secondImage)

        if oldRequestSucceeds {
            await firstGate.succeed(with: Data([0x01]))
        } else {
            await firstGate.fail()
        }
        await firstGate.waitUntilCompleted()
        await Task.yield()

        #expect(renderer.displayedContainers.count == 1)
        #expect(renderer.displayedContainers.last?.image === secondImage)
        #expect(failureCount == 0)
    }

    @Test("Retry swaps failure for placeholder and sends the request only once")
    func retryRestoresPlaceholder() async throws {
        let image = try TestImageFactory.platformImage()
        let first = ResponseGate()
        let second = ResponseGate()
        let client = TwoAttemptPresentationClient(first: first, second: second)
        let renderer = RecordingImageViewRenderer()
        let placeholder = UIView()
        let failedView = UIView()
        let didFail = TestGate()
        var retryAction: (@MainActor () -> Void)?
        let view = NetworkImageView(
            pipeline: presentationPipeline(client: client, containers: [0x01: ImageContainer(image: image)]),
            renderer: renderer,
            placeholderView: placeholder,
        ) { _, retry in
            retryAction = retry
            Task { await didFail.open() }
            return failedView
        }

        #expect(placeholder.superview === view)
        view.setImage(ImageRequest(url: TestURL.first))
        await first.waitUntilStarted()
        #expect(placeholder.superview === view)
        await first.fail()
        await didFail.wait()
        #expect(failedView.superview === view)
        #expect(placeholder.superview == nil)
        let retry = try #require(retryAction)

        retry()
        retry()
        #expect(placeholder.superview === view)
        #expect(failedView.superview == nil)
        await second.waitUntilStarted()
        await second.succeed(with: Data([0x01]))
        let displayed = await renderer.nextDisplay()

        #expect(displayed.image === image)
        #expect(placeholder.superview == nil)
        #expect(await client.requestCount == 2)
    }

    @Test("Reset and replacement invalidate a retained retry callback", arguments: [true, false])
    func invalidatesOldRetry(replacesRequest: Bool) async throws {
        let image = try TestImageFactory.platformImage()
        let first = ResponseGate()
        let second = ResponseGate()
        let client = TwoAttemptPresentationClient(first: first, second: second)
        let renderer = RecordingImageViewRenderer()
        let placeholder = UIView()
        let failedView = UIView()
        let didFail = TestGate()
        var retryAction: (@MainActor () -> Void)?
        let view = NetworkImageView(
            pipeline: presentationPipeline(client: client, containers: [0x01: ImageContainer(image: image)]),
            renderer: renderer,
            placeholderView: placeholder,
        ) { _, retry in
            retryAction = retry
            Task { await didFail.open() }
            return failedView
        }

        view.setImage(ImageRequest(url: TestURL.first))
        await first.waitUntilStarted()
        await first.fail()
        await didFail.wait()
        let retry = try #require(retryAction)

        if replacesRequest {
            view.setImage(ImageRequest(url: TestURL.second))
            await second.waitUntilStarted()
        } else {
            view.reset()
        }
        retry()
        #expect(failedView.superview == nil)
        #expect(placeholder.superview === view)

        await second.succeed(with: Data([0x01]))
        if replacesRequest {
            _ = await renderer.nextDisplay()
        } else {
            await Task.yield()
            #expect(renderer.displayedContainers.isEmpty)
        }
        #expect(await client.requestCount == (replacesRequest ? 2 : 1))
    }

    @Test("Cancellation permits the same resolved request to restart")
    func cancellationPermitsRestart() async throws {
        let image = try TestImageFactory.platformImage()
        let gate = ResponseGate()
        let client = RoutingPresentationClient(gates: [TestURL.first: gate])
        let renderer = RecordingImageViewRenderer()
        let view = NetworkImageView(
            pipeline: presentationPipeline(
                client: client,
                containers: [
                    0x01: ImageContainer(image: image),
                ],
            ),
            renderer: renderer,
        )
        let request = try ImageRequest(
            url: TestURL.first,
            displayScale: 1,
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
        #expect(await client.requestCount == 2)
    }

    @Test("The URL convenience resolves a point target from view traits")
    func urlConvenienceResolvesDisplayScale() async throws {
        let image = try TestImageFactory.platformImage()
        let gate = ResponseGate()
        await gate.succeed(with: Data([0x01]))
        let client = RoutingPresentationClient(gates: [TestURL.first: gate])
        let decoder = RecordingPresentationDecoder(
            container: ImageContainer(image: image),
        )
        let renderer = RecordingImageViewRenderer()
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [decoder],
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
            height: UInt64((target.height * expectedScale).rounded(.up)),
        )
        #expect(input.pixelTarget == expectedPixelTarget)
        #expect(input.displayScale == expectedScale)
    }

    @Test("An invalid URL target clears presentation without touching the Client")
    func invalidURLTargetDoesNotLoad() async throws {
        let gate = ResponseGate()
        await gate.succeed(with: Data([0x01]))
        let client = RoutingPresentationClient(gates: [TestURL.first: gate])
        let renderer = RecordingImageViewRenderer()
        let failedView = UIView()
        var receivedError: PresentationRequestError?
        var hasRetry = false
        let view = NetworkImageView(
            pipeline: presentationPipeline(client: client, containers: [:]),
            renderer: renderer,
            placeholderView: nil,
        ) { error, retry in
            receivedError = error as? PresentationRequestError
            hasRetry = retry != nil
            return failedView
        }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.addSubview(view)

        view.setImage(with: TestURL.first, target: .zero)
        await Task.yield()

        #expect(await client.requestCount == 0)
        #expect(renderer.resetCount == 1)
        #expect(renderer.displayedContainers.isEmpty)
        #expect(receivedError == .invalidTargetSize)
        #expect(!hasRetry)
        #expect(failedView.superview === view)
    }

    @Test("A reset during failure view installation leaves only the placeholder")
    func resetDuringFailureViewInstallation() {
        let client = RoutingPresentationClient(gates: [:])
        let renderer = RecordingImageViewRenderer()
        let placeholder = UIView()
        let failedView = ResettingFailureView()
        let view = NetworkImageView(
            pipeline: presentationPipeline(client: client, containers: [:]),
            renderer: renderer,
            placeholderView: placeholder,
        ) { _, _ in failedView }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.addSubview(view)

        view.setImage(with: TestURL.first, target: .zero)

        #expect(placeholder.superview === view)
        #expect(failedView.superview == nil)
        #expect(renderer.view.superview === view)
    }

    @Test("A detached URL intent waits for a concrete window scale")
    func detachedURLIntentIsDeferred() async throws {
        let image = try TestImageFactory.platformImage()
        let gate = ResponseGate()
        await gate.succeed(with: Data([0x01]))
        let client = RoutingPresentationClient(gates: [TestURL.first: gate])
        let renderer = RecordingImageViewRenderer()
        let view = NetworkImageView(
            pipeline: presentationPipeline(
                client: client,
                containers: [
                    0x01: ImageContainer(image: image),
                ],
            ),
            renderer: renderer,
        )

        view.setImage(with: TestURL.first)
        await Task.yield()

        #expect(await client.requestCount == 0)
        #expect(renderer.displayedImage == nil)

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.addSubview(view)
        let rendered = await renderer.nextDisplay()

        #expect(rendered.image === image)
        #expect(await client.requestCount == 1)
    }

    @Test("Detaching preserves a loaded image")
    func detachPreservesLoadedImage() async throws {
        let image = try TestImageFactory.platformImage()
        let gate = ResponseGate()
        await gate.succeed(with: Data([0x01]))
        let client = RoutingPresentationClient(gates: [TestURL.first: gate])
        let renderer = RecordingImageViewRenderer()
        let view = NetworkImageView(
            pipeline: presentationPipeline(
                client: client,
                containers: [
                    0x01: ImageContainer(image: image),
                ],
            ),
            renderer: renderer,
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.addSubview(view)

        view.setImage(with: TestURL.first)
        _ = await renderer.nextDisplay()
        let resetCount = renderer.resetCount

        view.removeFromSuperview()

        #expect(renderer.displayedImage === image)
        #expect(renderer.resetCount == resetCount)
    }

    @Test("Reset clears the displayed image and request identity")
    func resetClearsPresentation() async throws {
        let image = try TestImageFactory.platformImage()
        let gate = ResponseGate()
        await gate.succeed(with: Data([0x01]))
        let client = RoutingPresentationClient(gates: [TestURL.first: gate])
        let renderer = RecordingImageViewRenderer()
        let view = NetworkImageView(
            pipeline: presentationPipeline(
                client: client,
                containers: [
                    0x01: ImageContainer(image: image),
                ],
            ),
            renderer: renderer,
        )
        let request = try ImageRequest(
            url: TestURL.first,
            displayScale: 1,
        )

        view.setImage(request)
        _ = await renderer.nextDisplay()
        view.reset()

        #expect(renderer.displayedImage == nil)
        #expect(renderer.resetCount == 2)
    }

    private func presentationPipeline(
        client: some NetworkClient,
        containers: [UInt8: ImageContainer],
    ) -> ImagePipeline {
        ImagePipeline(
            networkClient: client,
            decoders: [BytePresentationDecoder(containers: containers)],
        )
    }
}

@MainActor
private final class ResettingFailureView: UIView {
    override func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)
        (newSuperview as? NetworkImageView)?.reset()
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

    func nextDisplay() async -> ImageContainer {
        if !pendingContainers.isEmpty {
            return pendingContainers.removeFirst()
        }
        return await withCheckedContinuation { continuation in
            displayContinuation = continuation
        }
    }
}

private actor RoutingPresentationClient: NetworkClient {
    let gates: [URL: ResponseGate]
    private(set) var requestCount = 0

    init(gates: [URL: ResponseGate]) {
        self.gates = gates
    }

    func request(for url: URL) throws -> NetworkRequest {
        requestCount += 1
        guard let gate = gates[url] else {
            throw PresentationTestError.missingResponse
        }
        return NetworkRequest(identity: .unique()) {
            try await gate.response()
        }
    }
}

private actor TwoAttemptPresentationClient: NetworkClient {
    let first: ResponseGate
    let second: ResponseGate
    private(set) var requestCount = 0

    init(first: ResponseGate, second: ResponseGate) {
        self.first = first
        self.second = second
    }

    func request(for url: URL) -> NetworkRequest {
        requestCount += 1
        let gate = requestCount == 1 ? first : second
        return NetworkRequest(identity: .unique()) { try await gate.response() }
    }
}

private actor ResponseGate {
    private var didStart = false
    private var didComplete = false
    private var outcome: Result<NetworkResponse, PresentationTestError>?
    private var responseContinuation: CheckedContinuation<
        Result<NetworkResponse, PresentationTestError>,
        Never,
    >?
    private var startContinuations: [CheckedContinuation<Void, Never>] = []
    private var completionContinuations: [CheckedContinuation<Void, Never>] = []

    func response() async throws -> NetworkResponse {
        didStart = true
        let starts = startContinuations
        startContinuations.removeAll()
        for continuation in starts {
            continuation.resume()
        }

        let result: Result<NetworkResponse, PresentationTestError>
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
                NetworkResponse(data: data, urlResponse: nil),
            ),
        )
    }

    func fail() {
        finish(with: .failure(.missingResponse))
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
        with outcome: Result<NetworkResponse, PresentationTestError>,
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
        displayScale: CGFloat,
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
        displayScale: CGFloat,
    ) -> ImageContainer? {
        lastInput = Input(
            pixelTarget: pixelTarget,
            displayScale: displayScale,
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
