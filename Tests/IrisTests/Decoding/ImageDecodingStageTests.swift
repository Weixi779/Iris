//
//  ImageDecodingStageTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/2.
//

import Foundation
@testable import Iris
import Testing

@Suite("Image decoding stage", .timeLimit(.minutes(1)))
struct ImageDecodingStageTests {
    @Test("Equal encoded and recipe identities execute the decoder once")
    func equalIdentityRunsOnce() async throws {
        let harness = try makeHarness(expectedStartCount: 1)
        let recipe = harness.recipe(identity: RecipeKey(value: 1))

        let first = await harness.stage.subscribe(harness.encodedData, recipe: recipe)
        let second = await harness.stage.subscribe(harness.encodedData, recipe: recipe)

        await harness.started.wait()
        #expect(await harness.recorder.invocations.count == 1)

        await harness.release.signal()
        _ = try await first.value()
        _ = try await second.value()
        #expect(await harness.recorder.invocations.count == 1)
    }

    @Test("Different recipe identities execute independent work")
    func recipeIdentitiesDoNotMerge() async throws {
        let harness = try makeHarness(expectedStartCount: 2)
        let size = try ImageDecodingSize(
            size: CGSize(width: 20, height: 10),
            scale: 2
        )

        let first = await harness.stage.subscribe(
            harness.encodedData,
            recipe: harness.recipe(identity: RecipeKey(value: 1))
        )
        let second = await harness.stage.subscribe(
            harness.encodedData,
            recipe: harness.recipe(identity: RecipeKey(value: 2), size: size)
        )

        await harness.started.wait()
        #expect(Set(await harness.recorder.invocations) == [nil, size])

        await harness.release.signal()
        _ = try await first.value()
        _ = try await second.value()
    }

    @Test("Cancelling one consumer preserves shared decode work")
    func oneConsumerCancellationPreservesAnother() async throws {
        let harness = try makeHarness(expectedStartCount: 1)
        let recipe = harness.recipe(identity: RecipeKey(value: 1))
        let cancelledConsumer = await harness.stage.subscribe(
            harness.encodedData,
            recipe: recipe
        )
        let remainingConsumer = await harness.stage.subscribe(
            harness.encodedData,
            recipe: recipe
        )

        await harness.started.wait()
        await cancelledConsumer.cancel()
        #expect(await harness.cancelled.count == 0)

        await harness.release.signal()
        _ = try await remainingConsumer.value()
        #expect(await harness.recorder.invocations.count == 1)
        #expect(await harness.cancelled.count == 0)
    }

    @Test("Cancelling the last consumer cancels the decoder task")
    func lastConsumerCancellationCancelsDecoder() async throws {
        let harness = try makeHarness(expectedStartCount: 1)
        let subscription = await harness.stage.subscribe(
            harness.encodedData,
            recipe: harness.recipe(identity: RecipeKey(value: 1))
        )

        await harness.started.wait()
        await subscription.cancel()
        await harness.cancelled.wait()

        #expect(await harness.recorder.invocations.count == 1)
        #expect(await harness.cancelled.count == 1)
    }
}

private struct StageTestHarness {
    let stage: ImageDecodingStage
    let encodedData: EncodedImageData
    let decoder: StageTestDecoder
    let recorder: StageTestRecorder
    let started: StageTestEvent
    let release: StageTestEvent
    let cancelled: StageTestEvent

    func recipe(
        identity: RecipeKey,
        size: ImageDecodingSize? = nil
    ) -> ImageDecodeRecipe {
        ImageDecodeRecipe(
            identity: ImageDecodeRecipeIdentity(identity),
            size: size,
            decoders: [decoder]
        )
    }
}

private func makeHarness(expectedStartCount: Int) throws -> StageTestHarness {
    let recorder = StageTestRecorder()
    let started = StageTestEvent(expectedCount: expectedStartCount)
    let release = StageTestEvent(expectedCount: 1)
    let cancelled = StageTestEvent(expectedCount: 1)
    let decoder = StageTestDecoder(
        container: ImageContainer(
            image: try TestImageFactory.platformImage(),
            animation: .poster
        ),
        recorder: recorder,
        started: started,
        release: release,
        cancelled: cancelled
    )

    return StageTestHarness(
        stage: ImageDecodingStage(),
        encodedData: EncodedImageData(
            data: Data([0x01]),
            workIdentity: EncodedDataWorkIdentity()
        ),
        decoder: decoder,
        recorder: recorder,
        started: started,
        release: release,
        cancelled: cancelled
    )
}

private struct RecipeKey: Hashable, Sendable {
    let value: Int
}

private actor StageTestRecorder {
    private(set) var invocations: [ImageDecodingSize?] = []

    func record(_ size: ImageDecodingSize?) {
        invocations.append(size)
    }
}

private struct StageTestDecoder: ImageDecoding {
    let container: ImageContainer
    let recorder: StageTestRecorder
    let started: StageTestEvent
    let release: StageTestEvent
    let cancelled: StageTestEvent

    func decode(
        _ data: Data,
        size: ImageDecodingSize?
    ) async throws -> ImageContainer? {
        await recorder.record(size)
        await started.signal()

        do {
            await release.wait()
            try Task.checkCancellation()
            return container
        } catch {
            await cancelled.signal()
            throw error
        }
    }
}

private actor StageTestEvent {
    let expectedCount: Int

    private(set) var count = 0
    private var nextWaiterId: UInt64 = 0
    private var waiters: [UInt64: CheckedContinuation<Void, Never>] = [:]

    init(expectedCount: Int) {
        self.expectedCount = expectedCount
    }

    func signal() {
        count += 1
        guard count >= expectedCount else { return }

        let continuations = waiters.values
        waiters.removeAll(keepingCapacity: false)
        for continuation in continuations {
            continuation.resume()
        }
    }

    func wait() async {
        guard count < expectedCount, !Task.isCancelled else { return }

        let waiterId = nextWaiterId
        nextWaiterId &+= 1
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard count < expectedCount, !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                waiters[waiterId] = continuation
            }
        } onCancel: {
            Task { await self.cancelWaiter(waiterId) }
        }
    }

    private func cancelWaiter(_ waiterId: UInt64) {
        waiters.removeValue(forKey: waiterId)?.resume()
    }
}
