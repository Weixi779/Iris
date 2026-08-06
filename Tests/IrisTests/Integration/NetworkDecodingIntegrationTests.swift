//
//  NetworkDecodingIntegrationTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/2.
//

import Foundation
import Testing

@testable import Iris

@Suite("Network to decoding integration", .timeLimit(.minutes(1)))
struct NetworkDecodingIntegrationTests {
    @Test("Encoded network data becomes a size-constrained image container")
    func networkDataDecodesIntoImageContainer() async throws {
        let encodedImage = try TestImageFactory.encodedImage(width: 8, height: 4)
        let network = NetworkStage(
            provider: FixtureNetworkProvider(data: encodedImage)
        )
        let decoding = ImageDecodingStage()
        let size = try ImageDecodingSize(
            size: CGSize(width: 2, height: 2),
            scale: 1
        )
        let url = try #require(URL(string: "https://example.test/image.png"))

        let networkOutput = try await network.load(url)
        let container = try await decoding.decode(
            networkOutput.encodedData,
            recipe: ImageDecodeRecipe(
                identity: ImageDecodeRecipeIdentity(
                    IntegrationRecipeValue(name: "thumbnail", size: size)
                ),
                size: size,
                decoders: [ImageDecoder()]
            )
        )

        #expect(networkOutput.encodedData.data == encodedImage)
        #expect(
            try TestImageFactory.pixelSize(of: container.image)
                == CGSize(width: 2, height: 1)
        )
        if case .poster = container.animation {
            // Expected.
        } else {
            Issue.record("A single-frame PNG must decode as a poster")
        }
    }

    @Test("Shared request work publishes one snapshot and runs one decode")
    func sharedRequestWorkSharesDecodeWork() async throws {
        let encodedImage = try TestImageFactory.encodedImage(width: 8, height: 4)
        let requestIdentityCompared = IntegrationSignal()
        let responseStarted = IntegrationSignal()
        let releaseResponse = IntegrationSignal()
        let provider = CoordinatedFixtureNetworkProvider(
            data: encodedImage,
            workIdentity: ImageNetworkRequestIdentity(
                ObservedRequestWorkValue(
                    value: 1,
                    comparisonObserved: requestIdentityCompared
                )
            ),
            responseStarted: responseStarted,
            releaseResponse: releaseResponse
        )
        let network = NetworkStage(provider: provider)

        let firstLoad = Task { try await network.load(IntegrationTestURL.value) }
        try await responseStarted.wait()
        let secondLoad = Task { try await network.load(IntegrationTestURL.value) }
        defer {
            firstLoad.cancel()
            secondLoad.cancel()
            releaseResponse.signal()
        }

        try await requestIdentityCompared.wait()
        releaseResponse.signal()

        let firstOutput = try await firstLoad.value
        let secondOutput = try await secondLoad.value
        #expect(await provider.responseCount == 1)
        #expect(
            firstOutput.encodedData.workIdentity
                == secondOutput.encodedData.workIdentity
        )

        let decodeStarted = IntegrationSignal()
        let releaseDecode = IntegrationSignal()
        let recorder = IntegrationDecodeRecorder(
            expectedInvocationCount: 1,
            expectedInvocationCountReached: decodeStarted,
            releaseInvocations: releaseDecode
        )
        let decoder = RecordingIntegrationDecoder(
            recorder: recorder,
            container: ImageContainer(
                image: try TestImageFactory.platformImage(),
                animation: .poster
            )
        )
        let decoding = ImageDecodingStage()
        let recipeCompared = IntegrationSignal()
        let recipe = ImageDecodeRecipe(
            identity: ImageDecodeRecipeIdentity(
                ObservedDecodeRecipeValue(
                    value: 1,
                    comparisonObserved: recipeCompared
                )
            ),
            decoders: [decoder]
        )

        let firstDecode = Task {
            try await decoding.decode(firstOutput.encodedData, recipe: recipe)
        }
        try await decodeStarted.wait()
        let secondDecode = Task {
            try await decoding.decode(secondOutput.encodedData, recipe: recipe)
        }
        defer {
            firstDecode.cancel()
            secondDecode.cancel()
            releaseDecode.signal()
        }

        try await recipeCompared.wait()
        releaseDecode.signal()

        _ = try await firstDecode.value
        _ = try await secondDecode.value
        #expect(await recorder.invocationCount == 1)
    }

    @Test("A new request work publishes a new snapshot and decodes twice")
    func newRequestWorkRunsIndependentDecodeWork() async throws {
        let encodedImage = try TestImageFactory.encodedImage(width: 8, height: 4)
        let network = NetworkStage(
            provider: FixtureNetworkProvider(data: encodedImage)
        )

        let firstOutput = try await network.load(IntegrationTestURL.value)
        let secondOutput = try await network.load(IntegrationTestURL.value)
        #expect(
            firstOutput.encodedData.workIdentity
                != secondOutput.encodedData.workIdentity
        )

        let bothDecodesStarted = IntegrationSignal()
        let releaseDecodes = IntegrationSignal()
        let recorder = IntegrationDecodeRecorder(
            expectedInvocationCount: 2,
            expectedInvocationCountReached: bothDecodesStarted,
            releaseInvocations: releaseDecodes
        )
        let decoder = RecordingIntegrationDecoder(
            recorder: recorder,
            container: ImageContainer(
                image: try TestImageFactory.platformImage(),
                animation: .poster
            )
        )
        let decoding = ImageDecodingStage()
        let recipe = ImageDecodeRecipe(
            identity: ImageDecodeRecipeIdentity(IntegrationRecipeValue(name: "full")),
            decoders: [decoder]
        )
        let firstDecode = Task {
            try await decoding.decode(firstOutput.encodedData, recipe: recipe)
        }
        let secondDecode = Task {
            try await decoding.decode(secondOutput.encodedData, recipe: recipe)
        }
        defer {
            firstDecode.cancel()
            secondDecode.cancel()
            releaseDecodes.signal()
        }

        try await bothDecodesStarted.wait()
        releaseDecodes.signal()

        _ = try await firstDecode.value
        _ = try await secondDecode.value
        #expect(await recorder.invocationCount == 2)
    }
}

private struct FixtureNetworkProvider: ImageNetworkProvider {
    let data: Data

    func request(for url: URL) async throws -> ImageNetworkRequest {
        ImageNetworkRequest(identity: ImageNetworkRequestIdentity(url)) {
            ImageNetworkResponse(data: data, urlResponse: nil)
        }
    }
}

private actor CoordinatedFixtureNetworkProvider: ImageNetworkProvider {
    private let data: Data
    private let workIdentity: ImageNetworkRequestIdentity
    private let responseStarted: IntegrationSignal
    private let releaseResponse: IntegrationSignal

    private(set) var responseCount = 0

    init(
        data: Data,
        workIdentity: ImageNetworkRequestIdentity,
        responseStarted: IntegrationSignal,
        releaseResponse: IntegrationSignal
    ) {
        self.data = data
        self.workIdentity = workIdentity
        self.responseStarted = responseStarted
        self.releaseResponse = releaseResponse
    }

    func request(for url: URL) async throws -> ImageNetworkRequest {
        ImageNetworkRequest(identity: workIdentity) { [self] in
            try await performResponse()
        }
    }

    private func performResponse() async throws -> ImageNetworkResponse {
        responseCount += 1
        responseStarted.signal()
        try await releaseResponse.wait()
        try Task.checkCancellation()
        return ImageNetworkResponse(data: data, urlResponse: nil)
    }
}

private struct ObservedRequestWorkValue: Hashable, Sendable {
    let value: Int
    let comparisonObserved: IntegrationSignal

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.comparisonObserved.signal()
        rhs.comparisonObserved.signal()
        return lhs.value == rhs.value
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(value)
    }
}

private struct ObservedDecodeRecipeValue: Hashable, Sendable {
    let value: Int
    let comparisonObserved: IntegrationSignal

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.comparisonObserved.signal()
        rhs.comparisonObserved.signal()
        return lhs.value == rhs.value
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(value)
    }
}

private struct RecordingIntegrationDecoder: ImageDecoding {
    let recorder: IntegrationDecodeRecorder
    let container: ImageContainer

    func decode(
        _ data: Data,
        size: ImageDecodingSize?
    ) async throws -> ImageContainer? {
        try await recorder.recordInvocation()
        return container
    }
}

private struct IntegrationRecipeValue: Hashable, Sendable {
    let name: String
    let size: ImageDecodingSize?

    init(name: String, size: ImageDecodingSize? = nil) {
        self.name = name
        self.size = size
    }
}

private actor IntegrationDecodeRecorder {
    private let expectedInvocationCount: Int
    private let expectedInvocationCountReached: IntegrationSignal
    private let releaseInvocations: IntegrationSignal

    private(set) var invocationCount = 0

    init(
        expectedInvocationCount: Int,
        expectedInvocationCountReached: IntegrationSignal,
        releaseInvocations: IntegrationSignal
    ) {
        self.expectedInvocationCount = expectedInvocationCount
        self.expectedInvocationCountReached = expectedInvocationCountReached
        self.releaseInvocations = releaseInvocations
    }

    func recordInvocation() async throws {
        invocationCount += 1
        if invocationCount == expectedInvocationCount {
            expectedInvocationCountReached.signal()
        }
        try await releaseInvocations.wait()
        try Task.checkCancellation()
    }
}

private final class IntegrationSignal: @unchecked Sendable {
    private typealias Waiter = CheckedContinuation<Void, any Error>

    private let lock = NSLock()
    private var isSignalled = false
    private var waiters: [UUID: Waiter] = [:]
    private var cancelledWaiterIds: Set<UUID> = []

    func signal() {
        lock.lock()
        guard !isSignalled else {
            lock.unlock()
            return
        }
        isSignalled = true
        let continuations = Array(waiters.values)
        waiters.removeAll()
        lock.unlock()

        for continuation in continuations {
            continuation.resume()
        }
    }

    func wait() async throws {
        let waiterId = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if isSignalled {
                    lock.unlock()
                    continuation.resume()
                } else if Task.isCancelled || cancelledWaiterIds.remove(waiterId) != nil {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters[waiterId] = continuation
                    lock.unlock()
                }
            }
        } onCancel: {
            cancel(waiterId: waiterId)
        }
    }

    private func cancel(waiterId: UUID) {
        lock.lock()
        let continuation = waiters.removeValue(forKey: waiterId)
        if continuation == nil, !isSignalled {
            cancelledWaiterIds.insert(waiterId)
        }
        lock.unlock()

        continuation?.resume(throwing: CancellationError())
    }
}

private enum IntegrationTestURL {
    static let value = URL(string: "https://example.test/image.png")!
}
