//
//  ImagePipelineTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/6.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics
import Foundation
@testable import Iris
import IrisTestSupport
import Testing

@Suite("Image pipeline", .timeLimit(.minutes(1)))
struct ImagePipelineTests {
    @Test("A public request loads and decodes its target representation")
    func endToEnd() async throws {
        let data = try TestImageFactory.encodedImage(width: 8, height: 4)
        let pipeline = ImagePipeline(
            networkClient: ImmediatePipelineClient(data: data),
        )
        let request = try ImageRequest(
            url: PipelineTestURL.value,
            pixelTarget: PixelSize(width: 2, height: 2),
            displayScale: 1,
        )

        let container = try await pipeline.image(for: request)

        #expect(
            try TestImageFactory.pixelSize(of: container.image)
                == CGSize(width: 2, height: 1),
        )
        if case .poster = container.animation {
            // Expected.
        } else {
            Issue.record("A single-frame image must decode as a poster")
        }
    }

    @Test("The Pipeline owns ordered decoder fallback")
    func orderedFallback() async throws {
        let recorder = PipelineDecoderRecorder()
        let container = ImageContainer(
            image: try TestImageFactory.platformImage(),
            animation: .poster,
        )
        let pipeline = ImagePipeline(
            networkClient: ImmediatePipelineClient(data: Data([0x01])),
            decoders: [
                RecordingPipelineDecoder(
                    name: "first",
                    outcome: .unsupported,
                    recorder: recorder,
                ),
                RecordingPipelineDecoder(
                    name: "second",
                    outcome: .decoded(container),
                    recorder: recorder,
                ),
            ],
        )
        let request = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 3,
        )

        _ = try await pipeline.image(for: request)

        #expect(await recorder.names == ["first", "second"])
        #expect(
            await recorder.inputs
                == [
                    PipelineDecodeInput(pixelTarget: nil, displayScale: 3),
                    PipelineDecodeInput(pixelTarget: nil, displayScale: 3),
                ],
        )
    }

    @Test("A byte-probing custom format decoder can precede ImageIO")
    func customFormatDecoder() async throws {
        let image = try TestImageFactory.platformImage()
        let pipeline = ImagePipeline(
            networkClient: ImmediatePipelineClient(
                data: Data([0x71, 0x6F, 0x69, 0x66]),
            ),
            decoders: [
                FakeQOIDecoder(image: image),
                ImageDecoder(),
            ],
        )
        let request = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 1,
        )

        let container = try await pipeline.image(for: request)

        if case .poster = container.animation {
            // Expected.
        } else {
            Issue.record("A custom static format must produce a poster")
        }
    }

    @Test("A claimed decoder failure stops fallback")
    func claimedFailure() async throws {
        let recorder = PipelineDecoderRecorder()
        let pipeline = ImagePipeline(
            networkClient: ImmediatePipelineClient(data: Data([0x01])),
            decoders: [
                RecordingPipelineDecoder(
                    name: "claimed",
                    outcome: .failure,
                    recorder: recorder,
                ),
                RecordingPipelineDecoder(
                    name: "fallback",
                    outcome: .unsupported,
                    recorder: recorder,
                ),
            ],
        )
        let request = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 1,
        )

        await #expect(throws: PipelineDecoderError.claimedFailure) {
            _ = try await pipeline.image(for: request)
        }
        #expect(await recorder.names == ["claimed"])
    }

    @Test("All unsupported decoders produce an explicit error")
    func unsupportedFormat() async throws {
        let pipeline = ImagePipeline(
            networkClient: ImmediatePipelineClient(data: Data([0x01])),
            decoders: [],
        )
        let request = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 1,
        )

        await #expect(throws: ImageDecodingError.unsupportedFormat) {
            _ = try await pipeline.image(for: request)
        }
    }

    @Test("Equal requests share one complete image work")
    func equalRequestsShareImageWork() async throws {
        let networkIdentityCompared = PipelineSignal()
        let decoderRecorder = PipelineDecoderRecorder()
        let container = ImageContainer(
            image: try TestImageFactory.platformImage(),
            animation: .poster,
        )
        let client = ControlledPipelineClient(
            data: Data([0x01]),
            identity: NetworkRequest.Identity(
                ObservedPipelineIdentity(
                    value: 1,
                    comparisonObserved: networkIdentityCompared,
                ),
            ),
        )
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [
                RecordingPipelineDecoder(
                    name: "decoder",
                    outcome: .decoded(container),
                    recorder: decoderRecorder,
                ),
            ],
        )
        let request = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 2,
        )

        let first = Task { try await pipeline.image(for: request) }
        defer {
            first.cancel()
            client.releaseResponse.signal()
        }
        try await client.responseStarted.wait()
        let second = Task { try await pipeline.image(for: request) }
        defer { second.cancel() }

        try await networkIdentityCompared.wait()
        client.releaseResponse.signal()

        _ = try await first.value
        _ = try await second.value
        #expect(await client.responseCount == 1)
        #expect(await decoderRecorder.names == ["decoder"])
    }

    @Test("Display scale remains part of Decode Work identity without a pixel target")
    func displayScaleSeparatesDecodeWork() async throws {
        let decodeStarted = PipelineCountEvent(expectedCount: 2)
        let releaseDecode = PipelineCountEvent(expectedCount: 1)
        let decodeProbe = ControlledPipelineDecoderProbe(
            container: ImageContainer(
                image: try TestImageFactory.platformImage(),
                animation: .poster,
            ),
            started: decodeStarted,
            release: releaseDecode,
        )
        let pipeline = ImagePipeline(
            networkClient: ImmediatePipelineClient(data: Data([0x01])),
            decoders: [ControlledPipelineDecoder(probe: decodeProbe)],
        )
        let firstRequest = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 2,
        )
        let secondRequest = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 3,
        )

        let encodedData = EncodedImageData(
            data: Data([0x01]),
            workIdentity: EncodedDataWorkIdentity(),
        )
        // Both calls must use the same snapshot. Otherwise separate encoded
        // identities could hide a missing displayScale in the Decode key.
        let first = Task { try await pipeline.decode(encodedData, for: firstRequest) }
        let second = Task { try await pipeline.decode(encodedData, for: secondRequest) }
        defer {
            first.cancel()
            second.cancel()
            Task { await releaseDecode.signal() }
        }
        try await decodeStarted.wait()

        #expect(
            Set(await decodeProbe.invocations.map(\.displayScale)) == [2, 3],
        )

        await releaseDecode.signal()
        _ = try await first.value
        _ = try await second.value
    }

    @Test("Different Request identities never merge complete image work")
    func differentRequestIdentitiesDoNotMerge() async throws {
        let client = UniquePipelineClient(data: Data([0x01]))
        let decoderRecorder = PipelineDecoderRecorder()
        let container = ImageContainer(
            image: try TestImageFactory.platformImage(),
            animation: .poster,
        )
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [
                RecordingPipelineDecoder(
                    name: "decoder",
                    outcome: .decoded(container),
                    recorder: decoderRecorder,
                ),
            ],
        )
        let request = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 1,
        )

        let first = Task { try await pipeline.image(for: request) }
        let second = Task { try await pipeline.image(for: request) }
        defer {
            first.cancel()
            second.cancel()
            Task { await client.releaseResponses.signal() }
        }

        try await client.responsesStarted.wait()
        await client.releaseResponses.signal()

        _ = try await first.value
        _ = try await second.value

        #expect(await client.responseCount == 2)
        #expect(await decoderRecorder.names == ["decoder", "decoder"])
    }

    @Test("Completed work is not retained as a cache")
    func sequentialLoadsRunAgain() async throws {
        let client = ImmediatePipelineClient(data: Data([0x01]))
        let recorder = PipelineDecoderRecorder()
        let container = ImageContainer(
            image: try TestImageFactory.platformImage(),
            animation: .poster,
        )
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [
                RecordingPipelineDecoder(
                    name: "decoder",
                    outcome: .decoded(container),
                    recorder: recorder,
                ),
            ],
        )
        let request = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 1,
        )

        _ = try await pipeline.image(for: request)
        _ = try await pipeline.image(for: request)

        #expect(await client.responseCount == 2)
        #expect(await recorder.names == ["decoder", "decoder"])
    }

    @Test("Client errors are preserved while the Consumer is active")
    func clientError() async throws {
        let pipeline = ImagePipeline(
            networkClient: FailingPipelineClient(
                error: URLError(.timedOut),
            ),
        )
        let request = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 1,
        )

        do {
            _ = try await pipeline.image(for: request)
            Issue.record("Expected the Client error")
        } catch let error as URLError {
            #expect(error.code == .timedOut)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Cancellation at the Network-to-Decode handoff starts no decoder")
    func handoffCancellation() async throws {
        let recorder = PipelineDecoderRecorder()
        let pipeline = ImagePipeline(
            networkClient: ImmediatePipelineClient(data: Data([0x01])),
            decoders: [
                RecordingPipelineDecoder(
                    name: "decoder",
                    outcome: .unsupported,
                    recorder: recorder,
                ),
            ],
        )
        let request = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 1,
        )
        let encodedData = EncodedImageData(
            data: Data([0x01]),
            workIdentity: EncodedDataWorkIdentity(),
        )
        let releaseHandoff = PipelineSignal()
        let consumer = Task {
            await releaseHandoff.waitIgnoringCancellation()
            return try await pipeline.decode(encodedData, for: request)
        }

        consumer.cancel()
        releaseHandoff.signal()

        await #expect(throws: CancellationError.self) {
            _ = try await consumer.value
        }
        #expect(await recorder.names.isEmpty)
    }

    @Test("A cancelled Decode execution is removed and can be retried")
    func cancelledDecodeCanBeRetried() async throws {
        let decodeStarted = PipelineCountEvent(expectedCount: 1)
        let releaseDecode = PipelineCountEvent(expectedCount: 1)
        let probe = ControlledPipelineDecoderProbe(
            container: ImageContainer(
                image: try TestImageFactory.platformImage(),
                animation: .poster,
            ),
            started: decodeStarted,
            release: releaseDecode,
        )
        let pipeline = ImagePipeline(
            networkClient: ImmediatePipelineClient(data: Data([0x01])),
            decoders: [ControlledPipelineDecoder(probe: probe)],
        )
        let request = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 1,
        )
        let encodedData = EncodedImageData(
            data: Data([0x01]),
            workIdentity: EncodedDataWorkIdentity(),
        )
        let cancelled = Task {
            try await pipeline.decode(encodedData, for: request)
        }
        defer {
            cancelled.cancel()
            Task { await releaseDecode.signal() }
        }

        try await decodeStarted.wait()
        cancelled.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await cancelled.value
        }

        await releaseDecode.signal()
        try await probe.cancelled.wait()
        _ = try await pipeline.decode(encodedData, for: request)

        #expect(await probe.invocations.count == 2)
    }

    @Test("Cancelling one equal-load Consumer during Network preserves shared work")
    func oneConsumerCancellationDuringNetwork() async throws {
        let networkIdentityCompared = PipelineSignal()
        let client = ControlledPipelineClient(
            data: try TestImageFactory.encodedImage(width: 2, height: 1),
            identity: NetworkRequest.Identity(
                ObservedPipelineIdentity(
                    value: 1,
                    comparisonObserved: networkIdentityCompared,
                ),
            ),
        )
        let pipeline = ImagePipeline(networkClient: client)
        let request = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 1,
        )

        let cancelled = Task { try await pipeline.image(for: request) }
        defer {
            cancelled.cancel()
            client.releaseResponse.signal()
        }
        try await client.responseStarted.wait()
        let remaining = Task { try await pipeline.image(for: request) }
        defer { remaining.cancel() }

        try await networkIdentityCompared.wait()
        cancelled.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await cancelled.value
        }

        client.releaseResponse.signal()
        _ = try await remaining.value
        #expect(await client.responseCount == 1)
        #expect(await client.cancellationCount == 0)
    }

    @Test("Cancelling one equal-load Consumer during Decode preserves shared work")
    func oneConsumerCancellationDuringDecode() async throws {
        let imageIdentityCompared = PipelineSignal()
        let client = ControlledPipelineClient(
            data: Data([0x01]),
            identity: NetworkRequest.Identity(
                ObservedPipelineIdentity(
                    value: 1,
                    comparisonObserved: imageIdentityCompared,
                ),
            ),
        )
        let decodeStarted = PipelineCountEvent(expectedCount: 1)
        let releaseDecode = PipelineCountEvent(expectedCount: 1)
        let decodeProbe = ControlledPipelineDecoderProbe(
            container: ImageContainer(
                image: try TestImageFactory.platformImage(),
                animation: .poster,
            ),
            started: decodeStarted,
            release: releaseDecode,
        )
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [ControlledPipelineDecoder(probe: decodeProbe)],
        )
        let request = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 1,
        )

        let cancelled = Task { try await pipeline.image(for: request) }
        defer {
            cancelled.cancel()
            client.releaseResponse.signal()
            Task { await releaseDecode.signal() }
        }
        try await client.responseStarted.wait()
        let remaining = Task { try await pipeline.image(for: request) }
        defer { remaining.cancel() }

        try await imageIdentityCompared.wait()
        client.releaseResponse.signal()
        try await decodeStarted.wait()

        cancelled.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await cancelled.value
        }

        #expect(await decodeProbe.invocations.count == 1)
        #expect(await decodeProbe.cancellationCount == 0)

        await releaseDecode.signal()
        _ = try await remaining.value

        #expect(await client.responseCount == 1)
        #expect(await decodeProbe.invocations.count == 1)
        #expect(await decodeProbe.cancellationCount == 0)
    }

    @Test("Cancelling one output variant preserves shared Network work")
    func oneOutputCancellationDuringNetwork() async throws {
        let networkIdentityCompared = PipelineSignal()
        let client = ControlledPipelineClient(
            data: try TestImageFactory.encodedImage(width: 2, height: 1),
            identity: NetworkRequest.Identity(
                ObservedPipelineIdentity(
                    value: 1,
                    comparisonObserved: networkIdentityCompared,
                ),
            ),
        )
        let pipeline = ImagePipeline(networkClient: client)
        let cancelledRequest = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 2,
        )
        let remainingRequest = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 3,
        )

        let cancelled = Task {
            try await pipeline.image(for: cancelledRequest)
        }
        defer {
            cancelled.cancel()
            client.releaseResponse.signal()
        }
        try await client.responseStarted.wait()
        let remaining = Task {
            try await pipeline.image(for: remainingRequest)
        }
        defer { remaining.cancel() }

        try await networkIdentityCompared.wait()
        cancelled.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await cancelled.value
        }

        #expect(await client.responseCount == 1)
        #expect(await client.cancellationCount == 0)

        client.releaseResponse.signal()
        _ = try await remaining.value

        #expect(await client.responseCount == 1)
        #expect(await client.cancellationCount == 0)
    }

    @Test("Cancelling the last Consumer cancels network work")
    func lastConsumerCancelsNetwork() async throws {
        let client = ControlledPipelineClient(data: Data([0x01]))
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [],
        )
        let request = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 1,
        )
        let consumer = Task { try await pipeline.image(for: request) }
        defer {
            consumer.cancel()
            client.releaseResponse.signal()
        }

        try await client.responseStarted.wait()
        consumer.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await consumer.value
        }
        client.releaseResponse.signal()
        try await client.responseFinished.wait()

        #expect(await client.cancellationCount == 1)
    }

    @Test("Cancelling the last Consumer cancels decode work")
    func lastConsumerCancelsDecode() async throws {
        let decodeStarted = PipelineCountEvent(expectedCount: 1)
        let releaseDecode = PipelineCountEvent(expectedCount: 1)
        let decodeProbe = ControlledPipelineDecoderProbe(
            container: ImageContainer(
                image: try TestImageFactory.platformImage(),
                animation: .poster,
            ),
            started: decodeStarted,
            release: releaseDecode,
        )
        let pipeline = ImagePipeline(
            networkClient: ImmediatePipelineClient(data: Data([0x01])),
            decoders: [ControlledPipelineDecoder(probe: decodeProbe)],
        )
        let request = try ImageRequest(
            url: PipelineTestURL.value,
            displayScale: 1,
        )
        let consumer = Task { try await pipeline.image(for: request) }
        defer {
            consumer.cancel()
            Task { await releaseDecode.signal() }
        }

        try await decodeStarted.wait()
        consumer.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await consumer.value
        }
        await releaseDecode.signal()
        try await decodeProbe.cancelled.wait()

        #expect(await decodeProbe.cancellationCount == 1)
    }
}

private actor ImmediatePipelineClient: NetworkClient {
    private let data: Data
    private(set) var responseCount = 0

    init(data: Data) {
        self.data = data
    }

    func request(for url: URL) -> NetworkRequest {
        NetworkRequest(identity: NetworkRequest.Identity(url)) { [self] in
            await response()
        }
    }

    private func response() -> NetworkResponse {
        responseCount += 1
        return NetworkResponse(data: data, urlResponse: nil)
    }
}

private struct FailingPipelineClient: NetworkClient {
    let error: URLError

    func request(for url: URL) -> NetworkRequest {
        NetworkRequest(identity: .unique()) {
            throw error
        }
    }
}

private actor ControlledPipelineClient: NetworkClient {
    nonisolated let responseStarted = PipelineSignal()
    nonisolated let releaseResponse = PipelineSignal()
    nonisolated let responseFinished = PipelineSignal()

    private let data: Data
    private let identity: NetworkRequest.Identity
    private(set) var responseCount = 0
    private(set) var cancellationCount = 0

    init(
        data: Data,
        identity: NetworkRequest.Identity = .unique(),
    ) {
        self.data = data
        self.identity = identity
    }

    func request(for url: URL) -> NetworkRequest {
        NetworkRequest(identity: identity) { [self] in
            try await response()
        }
    }

    private func response() async throws -> NetworkResponse {
        responseCount += 1
        responseStarted.signal()
        await releaseResponse.waitIgnoringCancellation()
        if Task.isCancelled {
            cancellationCount += 1
        }
        responseFinished.signal()
        try Task.checkCancellation()
        return NetworkResponse(data: data, urlResponse: nil)
    }
}

private actor UniquePipelineClient: NetworkClient {
    nonisolated let responsesStarted = PipelineCountEvent(expectedCount: 2)
    nonisolated let releaseResponses = PipelineCountEvent(expectedCount: 1)

    private let data: Data
    private(set) var responseCount = 0

    init(data: Data) {
        self.data = data
    }

    func request(for url: URL) -> NetworkRequest {
        NetworkRequest(identity: .unique()) { [self] in
            try await response()
        }
    }

    private func response() async throws -> NetworkResponse {
        responseCount += 1
        await responsesStarted.signal()
        await releaseResponses.waitIgnoringCancellation()
        return NetworkResponse(data: data, urlResponse: nil)
    }
}

private struct PipelineDecodeInput: Hashable, Sendable {
    let pixelTarget: PixelSize?
    let displayScale: CGFloat
}

private enum PipelineDecoderOutcome: Sendable {
    case unsupported
    case decoded(ImageContainer)
    case failure
}

private enum PipelineDecoderError: Error {
    case claimedFailure
}

private struct FakeQOIDecoder: ImageDecoding {
    let image: PlatformImage

    func decode(
        _ data: Data,
        pixelTarget: PixelSize?,
        displayScale: CGFloat,
    ) -> ImageContainer? {
        guard data.starts(with: [0x71, 0x6F, 0x69, 0x66]) else {
            return nil
        }
        return ImageContainer(image: image, animation: .poster)
    }
}

private actor PipelineDecoderRecorder {
    private(set) var names: [String] = []
    private(set) var inputs: [PipelineDecodeInput] = []

    func record(
        name: String,
        pixelTarget: PixelSize?,
        displayScale: CGFloat,
    ) {
        names.append(name)
        inputs.append(
            PipelineDecodeInput(
                pixelTarget: pixelTarget,
                displayScale: displayScale,
            ),
        )
    }
}

private struct RecordingPipelineDecoder: ImageDecoding {
    let name: String
    let outcome: PipelineDecoderOutcome
    let recorder: PipelineDecoderRecorder

    func decode(
        _ data: Data,
        pixelTarget: PixelSize?,
        displayScale: CGFloat,
    ) async throws -> ImageContainer? {
        await recorder.record(
            name: name,
            pixelTarget: pixelTarget,
            displayScale: displayScale,
        )
        return switch outcome {
        case .unsupported:
            nil
        case let .decoded(container):
            container
        case .failure:
            throw PipelineDecoderError.claimedFailure
        }
    }
}

private actor ControlledPipelineDecoderProbe {
    let cancelled = PipelineCountEvent(expectedCount: 1)

    private let container: ImageContainer
    private let started: PipelineCountEvent
    private let release: PipelineCountEvent
    private(set) var invocations: [PipelineDecodeInput] = []
    private(set) var cancellationCount = 0

    init(
        container: ImageContainer,
        started: PipelineCountEvent,
        release: PipelineCountEvent,
    ) {
        self.container = container
        self.started = started
        self.release = release
    }

    func decode(
        pixelTarget: PixelSize?,
        displayScale: CGFloat,
    ) async throws -> ImageContainer {
        invocations.append(
            PipelineDecodeInput(
                pixelTarget: pixelTarget,
                displayScale: displayScale,
            ),
        )
        await started.signal()
        await release.waitIgnoringCancellation()
        if Task.isCancelled {
            cancellationCount += 1
            await cancelled.signal()
        }
        try Task.checkCancellation()
        return container
    }
}

private struct ControlledPipelineDecoder: ImageDecoding {
    let probe: ControlledPipelineDecoderProbe

    func decode(
        _ data: Data,
        pixelTarget: PixelSize?,
        displayScale: CGFloat,
    ) async throws -> ImageContainer? {
        try await probe.decode(
            pixelTarget: pixelTarget,
            displayScale: displayScale,
        )
    }
}

private struct ObservedPipelineIdentity: Hashable, Sendable {
    let value: Int
    let comparisonObserved: PipelineSignal

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.comparisonObserved.signal()
        rhs.comparisonObserved.signal()
        return lhs.value == rhs.value
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(value)
    }
}

private final class PipelineSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var isSignalled = false
    private var continuations: [
        UUID: CheckedContinuation<Void, Never>
    ] = [:]

    func signal() {
        lock.lock()
        guard !isSignalled else {
            lock.unlock()
            return
        }
        isSignalled = true
        let continuations = Array(continuations.values)
        self.continuations.removeAll()
        lock.unlock()

        for continuation in continuations {
            continuation.resume()
        }
    }

    func wait() async throws {
        let identity = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                if isSignalled || Task.isCancelled {
                    lock.unlock()
                    continuation.resume()
                } else {
                    continuations[identity] = continuation
                    lock.unlock()
                }
            }
        } onCancel: {
            cancelWaiter(identity)
        }
        try Task.checkCancellation()
    }

    func waitIgnoringCancellation() async {
        let identity = UUID()
        await withCheckedContinuation { continuation in
            lock.lock()
            if isSignalled {
                lock.unlock()
                continuation.resume()
            } else {
                continuations[identity] = continuation
                lock.unlock()
            }
        }
    }

    private func cancelWaiter(_ identity: UUID) {
        lock.lock()
        let continuation = continuations.removeValue(forKey: identity)
        lock.unlock()
        continuation?.resume()
    }
}

private actor PipelineCountEvent {
    private let expectedCount: Int
    private var count = 0
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    init(expectedCount: Int) {
        self.expectedCount = expectedCount
    }

    func signal() {
        count += 1
        guard count >= expectedCount else { return }
        let waiters = Array(waiters.values)
        self.waiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    func wait() async throws {
        guard count < expectedCount else { return }
        let identity = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard count < expectedCount, !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                waiters[identity] = continuation
            }
        } onCancel: {
            Task { await self.cancelWaiter(identity) }
        }
        try Task.checkCancellation()
    }

    func waitIgnoringCancellation() async {
        guard count < expectedCount else { return }
        let identity = UUID()
        await withCheckedContinuation { continuation in
            guard count < expectedCount else {
                continuation.resume()
                return
            }
            waiters[identity] = continuation
        }
    }

    private func cancelWaiter(_ identity: UUID) {
        waiters.removeValue(forKey: identity)?.resume()
    }
}

private enum PipelineTestURL {
    static let value = URL(string: "https://example.test/image.png")!
}
