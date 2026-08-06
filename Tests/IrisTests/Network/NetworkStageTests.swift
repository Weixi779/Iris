//
//  NetworkStageTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/2.
//

import Foundation
import Testing

@testable import Iris

@Suite("Pipeline network stage")
struct NetworkStageTests {
    @Test("Concurrent equal request work publishes one shared encoded identity")
    func equalRequestWorkIsShared() async throws {
        let didCompareIdentity = StageSignal()
        let provider = ControlledStageProvider(
            workIdentity: ImageNetworkRequestIdentity(
                MergeIdentityKey(rawValue: 1, didCompare: didCompareIdentity)
            )
        )
        let stage = NetworkStage(provider: provider)
        let first = Task { try await stage.load(StageTestURL.value) }
        await provider.responseStarted.wait()

        let second = Task { try await stage.load(StageTestURL.value) }
        await didCompareIdentity.wait()
        provider.releaseResponse.signal()

        let firstOutput = try await first.value
        let secondOutput = try await second.value
        let counts = await provider.counts()

        #expect(counts.requests == 2)
        #expect(counts.responses == 1)
        #expect(firstOutput.encodedData.data == Data([1, 2, 3]))
        #expect(firstOutput.encodedData.workIdentity == secondOutput.encodedData.workIdentity)
    }

    @Test("Cancelling one merged consumer keeps the shared response alive")
    func oneCancelledConsumerDoesNotCancelSharedResponse() async throws {
        let didCompareIdentity = StageSignal()
        let provider = ControlledStageProvider(
            workIdentity: ImageNetworkRequestIdentity(
                MergeIdentityKey(rawValue: 1, didCompare: didCompareIdentity)
            )
        )
        let stage = NetworkStage(provider: provider)
        let first = Task { try await stage.load(StageTestURL.value) }
        await provider.responseStarted.wait()

        let second = Task { try await stage.load(StageTestURL.value) }
        defer {
            first.cancel()
            second.cancel()
            provider.releaseResponse.signal()
        }
        await didCompareIdentity.wait()
        first.cancel()

        do {
            _ = try await first.value
            Issue.record("Expected the first consumer to be cancelled")
        } catch is CancellationError {
            // Expected.
        }

        provider.releaseResponse.signal()
        let secondOutput = try await second.value
        let counts = await provider.counts()

        #expect(secondOutput.encodedData.data == Data([1, 2, 3]))
        #expect(counts.responses == 1)
    }

    @Test("Cancelling the last consumer cancels the provider response task")
    func lastCancelledConsumerCancelsProviderResponse() async {
        let provider = CancellationProbeStageProvider()
        let stage = NetworkStage(provider: provider)
        let consumer = Task { try await stage.load(StageTestURL.value) }
        defer {
            consumer.cancel()
            provider.releaseResponse.signal()
        }
        await provider.responseStarted.wait()

        consumer.cancel()
        do {
            _ = try await consumer.value
            Issue.record("Expected the last consumer to be cancelled")
        } catch is CancellationError {
            // Expected.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        // Always release the operation so a regression reports a false
        // cancellation observation instead of leaving a suspended task behind.
        provider.releaseResponse.signal()
        await provider.responseFinished.wait()

        #expect(await provider.didObserveResponseTaskCancellation)
    }

    @Test("A new request work publishes a fresh encoded identity")
    func newRequestWorkGetsFreshIdentity() async throws {
        let provider = ImmediateStageProvider(
            workIdentity: ImageNetworkRequestIdentity("same-request")
        )
        let stage = NetworkStage(provider: provider)

        let first = try await stage.load(StageTestURL.value)
        let second = try await stage.load(StageTestURL.value)

        #expect(first.encodedData.workIdentity != second.encodedData.workIdentity)
        #expect(await provider.responseCount == 2)
    }

    @Test("Unique request identities execute independently through the pool")
    func uniqueIdentitiesExecuteIndependently() async throws {
        let provider = ImmediateStageProvider()
        let stage = NetworkStage(provider: provider)

        let first = try await stage.load(StageTestURL.value)
        let second = try await stage.load(StageTestURL.value)

        #expect(first.encodedData.workIdentity != second.encodedData.workIdentity)
        #expect(await provider.responseCount == 2)
    }

    @Test("Provider cancellation error is preserved while consumer is alive")
    func underlyingCancellationErrorIsPreserved() async {
        let stage = NetworkStage(
            provider: FailingStageProvider(error: URLError(.cancelled))
        )

        do {
            _ = try await stage.load(StageTestURL.value)
            Issue.record("Expected a transport error")
        } catch let error as URLError {
            #expect(error.code == .cancelled)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("A cancelled consumer is normalized to CancellationError")
    func cancelledConsumerIsNormalized() async {
        let provider = DelayedFailureStageProvider()
        let stage = NetworkStage(provider: provider)
        let task = Task { try await stage.load(StageTestURL.value) }

        await provider.responseStarted.wait()
        task.cancel()
        provider.releaseResponse.signal()

        do {
            _ = try await task.value
            Issue.record("Expected cancellation")
        } catch is CancellationError {
            // Expected.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}

private struct MergeIdentityKey: Hashable, Sendable {
    let rawValue: Int
    let didCompare: StageSignal

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.didCompare.signal()
        rhs.didCompare.signal()
        return lhs.rawValue == rhs.rawValue
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue)
    }
}

private actor ControlledStageProvider: ImageNetworkProvider {
    let responseStarted = StageSignal()
    let releaseResponse = StageSignal()

    private let workIdentity: ImageNetworkRequestIdentity
    private var requestCount = 0
    private var responseCount = 0

    init(workIdentity: ImageNetworkRequestIdentity) {
        self.workIdentity = workIdentity
    }

    func request(for url: URL) async throws -> ImageNetworkRequest {
        requestCount += 1
        return ImageNetworkRequest(identity: workIdentity) { [self] in
            try await performResponse()
        }
    }

    private func performResponse() async throws -> ImageNetworkResponse {
        responseCount += 1
        responseStarted.signal()
        await releaseResponse.wait()
        try Task.checkCancellation()
        return ImageNetworkResponse(data: Data([1, 2, 3]), urlResponse: nil)
    }

    func counts() -> (requests: Int, responses: Int) {
        (requestCount, responseCount)
    }
}

private actor ImmediateStageProvider: ImageNetworkProvider {
    private let makeWorkIdentity: @Sendable () -> ImageNetworkRequestIdentity
    private(set) var responseCount = 0

    init(workIdentity: ImageNetworkRequestIdentity) {
        makeWorkIdentity = { workIdentity }
    }

    init() {
        makeWorkIdentity = { .unique() }
    }

    func request(for url: URL) async throws -> ImageNetworkRequest {
        ImageNetworkRequest(identity: makeWorkIdentity()) { [self] in
            await makeResponse()
        }
    }

    private func makeResponse() -> ImageNetworkResponse {
        responseCount += 1
        return ImageNetworkResponse(data: Data([UInt8(responseCount)]), urlResponse: nil)
    }
}

private actor CancellationProbeStageProvider: ImageNetworkProvider {
    let responseStarted = StageSignal()
    let releaseResponse = StageSignal()
    let responseFinished = StageSignal()

    private(set) var didObserveResponseTaskCancellation = false

    func request(for url: URL) async throws -> ImageNetworkRequest {
        ImageNetworkRequest(
            identity: ImageNetworkRequestIdentity("cancellation-probe")
        ) { [self] in
            try await performResponse()
        }
    }

    private func performResponse() async throws -> ImageNetworkResponse {
        responseStarted.signal()
        await releaseResponse.wait()
        didObserveResponseTaskCancellation = Task.isCancelled
        responseFinished.signal()
        try Task.checkCancellation()
        return ImageNetworkResponse(data: Data([1, 2, 3]), urlResponse: nil)
    }
}

private struct FailingStageProvider: ImageNetworkProvider {
    let error: URLError

    func request(for url: URL) async throws -> ImageNetworkRequest {
        ImageNetworkRequest(identity: .unique()) {
            throw error
        }
    }
}

private actor DelayedFailureStageProvider: ImageNetworkProvider {
    let responseStarted = StageSignal()
    let releaseResponse = StageSignal()

    func request(for url: URL) async throws -> ImageNetworkRequest {
        ImageNetworkRequest(identity: .unique()) { [self] in
            try await performResponse()
        }
    }

    private func performResponse() async throws -> ImageNetworkResponse {
        responseStarted.signal()
        await releaseResponse.wait()
        throw URLError(.cancelled)
    }
}

private final class StageSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var isSignalled = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isSignalled {
                lock.unlock()
                continuation.resume()
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    func signal() {
        lock.lock()
        guard !isSignalled else {
            lock.unlock()
            return
        }
        isSignalled = true
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }
}

private enum StageTestURL {
    static let value = URL(string: "https://example.com/image.png")!
}
