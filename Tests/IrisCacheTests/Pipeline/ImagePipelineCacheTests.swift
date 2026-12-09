//
//  ImagePipelineCacheTests.swift
//  IrisCacheTests
//
//  Created by weixi on 2026/8/9.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics
import Foundation
@testable import Iris
import IrisCache
import IrisTestSupport
import Testing

#if os(iOS)
import UIKit
#endif

@Suite("Image pipeline caching", .timeLimit(.minutes(1)))
struct ImagePipelineCacheTests {
    @MainActor
    @Test("A memory warning clears the image cache and rejects an in-flight fill", arguments: [false, true])
    func memoryWarningRejectsInFlightFill(customStore: Bool) async throws {
        let configuration = try ImageMemoryConfiguration()
        let budget = ImageMemoryBudget(configuration: configuration, isInBackground: false)
        #if os(iOS)
        let center = NotificationCenter()
        budget.observeApplicationNotifications(on: center)
        #endif
        let cache: ImageCache
        if customStore {
            cache = try ImageCache(memory: budget, keyProvider: URLCacheKeyProvider()) { byteLimit in
                #expect(byteLimit == 56 * 1024 * 1024)
                return CacheImageStore()
            }
        } else {
            cache = try ImageCache(memory: budget)
        }

        let container = try posterContainer()
        let warmRequest = try cacheRequest(url: URL(string: "https://example.test/warm.png")!)
        let request = try cacheRequest()
        cache.insert(container, for: warmRequest)
        try #require(cache.value(for: warmRequest) != nil)

        let started = CacheCountEvent(expectedCount: 1)
        let release = CacheSignal()
        let decoder = CacheDecoder(outcome: .container(container), decodeObserved: started, releaseDecode: release)
        let pipeline = ImagePipeline(
            networkClient: CacheClient(data: Data([0x01])),
            decoders: [decoder],
            imageCache: cache,
        )
        let load = Task { try await pipeline.image(for: request) }
        defer {
            load.cancel()
            release.signal()
        }
        try await started.wait()

        #if os(iOS)
        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #else
        budget.handle(.warning)
        #endif
        #expect(cache.value(for: warmRequest) == nil)
        release.signal()

        #expect(try await load.value.image === container.image)
        #expect(cache.value(for: request) == nil)
        _ = try await pipeline.image(for: request)
        #expect(cache.value(for: request)?.image === container.image)
        #expect(await decoder.decodeCount == 2)
    }

    #if os(iOS)
    @MainActor
    @Test("The image cache keeps its budget and system observation alive until release")
    func observationLifetimeFollowsCache() throws {
        let configuration = try ImageMemoryConfiguration()
        let center = NotificationCenter()
        var budget: ImageMemoryBudget? = ImageMemoryBudget(configuration: configuration, isInBackground: false)
        weak var observedBudget = budget
        try #require(budget).observeApplicationNotifications(on: center)
        var cache: ImageCache? = try ImageCache(memory: #require(budget))

        budget = nil
        #expect(observedBudget != nil)
        let request = try cacheRequest()
        let container = try posterContainer()
        cache?.insert(container, for: request)
        try #require(cache?.value(for: request) != nil)

        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(cache?.value(for: request) == nil)
        cache?.insert(container, for: request)
        #expect(cache?.value(for: request) == nil)
        center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        cache?.insert(container, for: request)
        #expect(cache?.value(for: request)?.image === container.image)

        cache = nil
        #expect(observedBudget == nil)
    }
    #endif

    @Test("A Memory hit bypasses Data, Client, and Decode")
    func memoryHitBypassesRemainingPipeline() async throws {
        let image = try TestImageFactory.platformImage()
        let imageStore = CacheImageStore()
        let imageCache = ImageCache(
            keyProvider: StringCacheKeyProvider(),
            store: imageStore,
        )
        let dataStore = CacheDataStore<String>(data: Data([0x01]))
        let dataCache = ImageDataCache(
            keyProvider: StringCacheKeyProvider(),
            store: dataStore,
        )
        let client = CacheClient(data: Data([0x02]))
        let decoder = CacheDecoder(
            outcome: .container(
                ImageContainer(image: image),
            ),
        )
        let request = try cacheRequest()
        imageCache.insert(ImageContainer(image: image), for: request)
        imageStore.resetObservations()
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [decoder],
            imageCache: imageCache,
            dataCache: dataCache,
        )

        let container = try await pipeline.image(for: request)

        #expect(container.image === image)
        #expect(container.animation == nil)
        #expect(imageStore.valueCount == 1)
        #expect(imageStore.insertCount == 0)
        #expect(await dataStore.valueCount == 0)
        #expect(await client.preparationCount == 0)
        #expect(await client.responseCount == 0)
        #expect(await decoder.decodeCount == 0)
    }

    @Test("An Image hit does not prepare a Data Cache access")
    func imageHitDoesNotResolveDataCacheKey() async throws {
        let image = try TestImageFactory.platformImage()
        let imageCache = ImageCache(
            keyProvider: StringCacheKeyProvider(),
            store: CacheImageStore(),
        )
        let dataKeyProbe = CacheKeyProviderProbe()
        let dataCache = ImageDataCache(
            keyProvider: SequencedCacheKeyProvider(probe: dataKeyProbe),
            store: CacheDataStore<Int>(data: Data([0x01])),
        )
        let request = try cacheRequest()
        imageCache.insert(ImageContainer(image: image), for: request)
        let pipeline = ImagePipeline(
            networkClient: CacheClient(data: Data([0x02])),
            decoders: [
                CacheDecoder(outcome: .container(try posterContainer())),
            ],
            imageCache: imageCache,
            dataCache: dataCache,
        )

        let container = try await pipeline.image(for: request)

        #expect(container.image === image)
        #expect(dataKeyProbe.callCount == 0)
    }

    @Test("Equal Data hits share one read and one Decode")
    func equalDataHitsShareReadAndDecode() async throws {
        let keyCompared = CacheSignal()
        let lookupStarted = CacheCountEvent(expectedCount: 1)
        let releaseLookup = CacheSignal()
        let dataStore = CacheDataStore<ObservedCacheKey>(
            data: Data([0x01]),
            lookupStarted: lookupStarted,
            releaseLookup: releaseLookup,
        )
        let dataCache = ImageDataCache(
            keyProvider: ObservedCacheKeyProvider(
                comparisonObserved: keyCompared,
            ),
            store: dataStore,
        )
        let client = CacheClient(data: Data([0x02]))
        let decoder = CacheDecoder(
            outcome: .container(try posterContainer()),
        )
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [decoder],
            dataCache: dataCache,
        )
        let request = try cacheRequest()

        let first = Task { try await pipeline.image(for: request) }
        defer {
            first.cancel()
            releaseLookup.signal()
        }
        try await lookupStarted.wait()
        let second = Task { try await pipeline.image(for: request) }
        defer { second.cancel() }

        try await keyCompared.wait()
        releaseLookup.signal()

        _ = try await first.value
        _ = try await second.value
        #expect(await dataStore.valueCount == 1)
        #expect(await decoder.decodeCount == 1)
        #expect(await client.preparationCount == 0)
        #expect(await client.responseCount == 0)
    }

    @Test("Independent cached snapshots do not share Decode")
    func independentCachedSnapshotsDoNotShareDecode() async throws {
        let lookupsStarted = CacheCountEvent(expectedCount: 2)
        let releaseLookups = CacheSignal()
        let decodesStarted = CacheCountEvent(expectedCount: 2)
        let releaseDecodes = CacheSignal()
        let dataStore = CacheDataStore<String>(
            data: Data([0x01]),
            lookupStarted: lookupsStarted,
            releaseLookup: releaseLookups,
        )
        let client = CacheClient(data: Data([0x02]))
        let decoder = CacheDecoder(
            outcome: .container(try posterContainer()),
            decodeObserved: decodesStarted,
            releaseDecode: releaseDecodes,
        )
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [decoder],
            imageCache: ImageCache(
                keyProvider: StringCacheKeyProvider(),
                store: CacheImageStore(),
            ),
            dataCache: ImageDataCache(
                keyProvider: ConstantCacheKeyProvider(key: "shared"),
                store: dataStore,
            ),
        )
        let firstRequest = try cacheRequest(
            url: URL(string: "https://example.test/first.png")!,
            pixelTarget: PixelSize(width: 80, height: 80),
        )
        let secondRequest = try cacheRequest(
            url: URL(string: "https://example.test/second.png")!,
            pixelTarget: PixelSize(width: 80, height: 80),
        )

        let first = Task { try await pipeline.image(for: firstRequest) }
        let second = Task { try await pipeline.image(for: secondRequest) }
        defer {
            first.cancel()
            second.cancel()
            releaseLookups.signal()
            releaseDecodes.signal()
        }

        try await lookupsStarted.wait()
        releaseLookups.signal()
        try await decodesStarted.wait()
        releaseDecodes.signal()

        _ = try await first.value
        _ = try await second.value
        #expect(await dataStore.valueCount == 2)
        #expect(await dataStore.valueKeys == ["shared", "shared"])
        #expect(await dataStore.insertCount == 0)
        #expect(await decoder.decodeCount == 2)
        #expect(
            await decoder.inputs
                == [
                    CacheDecodeInput(
                        pixelTarget: PixelSize(validWidth: 80, height: 80),
                        displayScale: 2,
                    ),
                    CacheDecodeInput(
                        pixelTarget: PixelSize(validWidth: 80, height: 80),
                        displayScale: 2,
                    ),
                ],
        )
        #expect(await client.preparationCount == 0)
        #expect(await client.responseCount == 0)
    }

    @Test("The last Consumer cancellation rejects Data returned by a cancellation-ignoring Store")
    func lastConsumerCancellationAfterDataLookupStartsNoFurtherWork() async throws {
        let lookupStarted = CacheCountEvent(expectedCount: 1)
        let lookupTaskCancelled = CacheSignal()
        let lookupFinished = CacheSignal()
        let releaseLookup = CacheSignal()
        let dataStore = CacheDataStore<String>(
            data: Data([0x01]),
            lookupStarted: lookupStarted,
            releaseLookup: releaseLookup,
            lookupTaskCancellationObserved: lookupTaskCancelled,
            lookupFinished: lookupFinished,
        )
        let client = CacheClient(data: Data([0x02]))
        let decoder = CacheDecoder(
            outcome: .container(try posterContainer()),
        )
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [decoder],
            dataCache: ImageDataCache(
                keyProvider: StringCacheKeyProvider(),
                store: dataStore,
            ),
        )

        let consumer = Task {
            try await pipeline.image(for: cacheRequest())
        }
        defer {
            consumer.cancel()
            releaseLookup.signal()
        }
        try await lookupStarted.wait()

        consumer.cancel()
        try await lookupTaskCancelled.wait()
        releaseLookup.signal()
        try await lookupFinished.wait()

        await #expect(throws: CancellationError.self) {
            _ = try await consumer.value
        }
        #expect(await dataStore.lookupCancellationObserved)
        #expect(await decoder.decodeCount == 0)
        #expect(await client.preparationCount == 0)
        #expect(await client.responseCount == 0)
    }

    @Test("A shared Data miss prepares Client once per Consumer")
    func dataMissPreparesEveryConsumer() async throws {
        let keyCompared = CacheSignal()
        let lookupStarted = CacheCountEvent(expectedCount: 1)
        let releaseLookup = CacheSignal()
        let dataStore = CacheDataStore<ObservedCacheKey>(
            data: nil,
            lookupStarted: lookupStarted,
            releaseLookup: releaseLookup,
        )
        let dataCache = ImageDataCache(
            keyProvider: ObservedCacheKeyProvider(
                comparisonObserved: keyCompared,
            ),
            store: dataStore,
        )
        let preparations = CacheCountEvent(expectedCount: 2)
        let releaseResponse = CacheSignal()
        let client = CacheClient(
            data: Data([0x01]),
            preparationObserved: preparations,
            releaseResponse: releaseResponse,
        )
        let decoder = CacheDecoder(
            outcome: .container(try posterContainer()),
        )
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [decoder],
            dataCache: dataCache,
        )
        let request = try cacheRequest()

        let first = Task { try await pipeline.image(for: request) }
        defer {
            first.cancel()
            releaseLookup.signal()
            releaseResponse.signal()
        }
        try await lookupStarted.wait()
        let second = Task { try await pipeline.image(for: request) }
        defer { second.cancel() }

        try await keyCompared.wait()
        releaseLookup.signal()
        try await preparations.wait()
        releaseResponse.signal()

        _ = try await first.value
        _ = try await second.value
        #expect(await dataStore.valueCount == 1)
        #expect(await client.preparationCount == 2)
    }

    @Test("A Data lookup error is reported and falls back to Network")
    func dataLookupErrorFallsBack() async throws {
        let failures = CacheFailureRecorder()
        let dataStore = CacheDataStore<String>(
            data: nil,
            lookupError: CacheTestFailure.lookup,
        )
        let dataCache = ImageDataCache(
            keyProvider: StringCacheKeyProvider(),
            store: dataStore,
        )
        let client = CacheClient(data: Data([0x01]))
        let expected = try posterContainer()
        let decoder = CacheDecoder(outcome: .container(expected))
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [decoder],
            dataCache: dataCache,
            onDataCacheFailure: failures.record,
        )
        let request = try cacheRequest()

        let container = try await pipeline.image(for: request)

        #expect(container.image === expected.image)
        #expect(await dataStore.valueCount == 1)
        #expect(await client.preparationCount == 1)
        #expect(await client.responseCount == 1)
        #expect(await decoder.decodeCount == 1)
        #expect(failures.values.count == 1)
        let failure = try #require(failures.values.first)
        #expect(failure.operation == .read)
        #expect(failure.url == request.url)
        #expect(failure.error as? CacheTestFailure == .lookup)
    }

    @Test("Consumers sharing a failed Data read receive one failure report")
    func sharedDataLookupFailureIsReportedOnce() async throws {
        let failures = CacheFailureRecorder()
        let keyCompared = CacheSignal()
        let lookupStarted = CacheCountEvent(expectedCount: 1)
        let releaseLookup = CacheSignal()
        let dataStore = CacheDataStore<ObservedCacheKey>(
            data: nil,
            lookupError: CacheTestFailure.lookup,
            lookupStarted: lookupStarted,
            releaseLookup: releaseLookup,
        )
        let pipeline = ImagePipeline(
            networkClient: CacheClient(data: Data([0x01])),
            decoders: [CacheDecoder(outcome: .container(try posterContainer()))],
            dataCache: ImageDataCache(
                keyProvider: ObservedCacheKeyProvider(comparisonObserved: keyCompared),
                store: dataStore,
            ),
            onDataCacheFailure: failures.record,
        )
        let request = try cacheRequest()
        let first = Task { try await pipeline.image(for: request) }
        defer {
            first.cancel()
            releaseLookup.signal()
        }
        try await lookupStarted.wait()
        let second = Task { try await pipeline.image(for: request) }
        defer { second.cancel() }
        try await keyCompared.wait()
        releaseLookup.signal()

        _ = try await first.value
        _ = try await second.value

        #expect(await dataStore.valueCount == 1)
        #expect(failures.values.count == 1)
        #expect(failures.values.first?.operation == .read)
        #expect(failures.values.first?.error as? CacheTestFailure == .lookup)
    }

    @Test("Store cancellation remains terminal without a failure report", arguments: [
        ImageDataCacheFailure.Operation.read,
        ImageDataCacheFailure.Operation.write,
    ])
    func storeCancellationRemainsTerminal(
        operation: ImageDataCacheFailure.Operation,
    ) async throws {
        let failures = CacheFailureRecorder()
        let imageStore = CacheImageStore()
        let dataStore = CacheDataStore<String>(
            data: nil,
            lookupError: operation == .read ? CancellationError() : nil,
            insertError: operation == .write ? CancellationError() : nil,
        )
        let client = CacheClient(data: Data([0x01]))
        let decoder = CacheDecoder(outcome: .container(try posterContainer()))
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [decoder],
            imageCache: ImageCache(store: imageStore),
            dataCache: ImageDataCache(store: dataStore),
            onDataCacheFailure: failures.record,
        )

        await #expect(throws: CancellationError.self) {
            _ = try await pipeline.image(for: cacheRequest())
        }

        #expect(failures.values.isEmpty)
        #expect(imageStore.insertCount == 0)
        #expect(await dataStore.valueCount == 1)
        #expect(await dataStore.insertCount == (operation == .read ? 0 : 1))
        #expect(await client.preparationCount == (operation == .read ? 0 : 1))
        #expect(await decoder.decodeCount == (operation == .read ? 0 : 1))
    }

    @Test("Cancellation during failure reporting stops recovery", arguments: [
        ImageDataCacheFailure.Operation.read,
        ImageDataCacheFailure.Operation.write,
    ])
    func cancellationDuringFailureReportingStopsRecovery(
        operation: ImageDataCacheFailure.Operation,
    ) async throws {
        let failures = CacheFailureRecorder()
        let imageStore = CacheImageStore()
        let dataStore = CacheDataStore<String>(
            data: nil,
            lookupError: operation == .read ? CacheTestFailure.lookup : nil,
            insertError: operation == .write ? CacheTestFailure.insert : nil,
        )
        let client = CacheClient(data: Data([0x01]))
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [CacheDecoder(outcome: .container(try posterContainer()))],
            imageCache: ImageCache(store: imageStore),
            dataCache: ImageDataCache(store: dataStore),
            onDataCacheFailure: { failure in
                failures.record(failure)
                withUnsafeCurrentTask { $0?.cancel() }
            },
        )

        await #expect(throws: CancellationError.self) {
            _ = try await pipeline.image(for: cacheRequest())
        }

        #expect(failures.values.count == 1)
        #expect(failures.values.first?.operation == operation)
        #expect(imageStore.insertCount == 0)
        #expect(await client.preparationCount == (operation == .read ? 0 : 1))
        #expect(await dataStore.insertCount == (operation == .read ? 0 : 1))
    }

    @Test("Consumers sharing a failed Data write receive one failure report")
    func sharedDataInsertFailureIsReportedOnce() async throws {
        let failures = CacheFailureRecorder()
        let networkKeyCompared = CacheSignal()
        let insertStarted = CacheCountEvent(expectedCount: 1)
        let releaseInsert = CacheSignal()
        let dataStore = CacheDataStore<String>(
            data: nil,
            insertError: CacheTestFailure.insert,
            insertStarted: insertStarted,
            releaseInsert: releaseInsert,
        )
        let client = CacheClient(
            data: Data([0x01]),
            identity: NetworkRequest.Identity(
                ObservedCacheNetworkIdentity(value: 1, comparisonObserved: networkKeyCompared),
            ),
        )
        let decoder = CacheDecoder(outcome: .container(try posterContainer()))
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [decoder],
            dataCache: ImageDataCache(store: dataStore),
            onDataCacheFailure: failures.record,
        )
        let request = try cacheRequest()
        let first = Task { try await pipeline.image(for: request) }
        defer {
            first.cancel()
            releaseInsert.signal()
        }
        try await insertStarted.wait()
        // Inner Network work is complete. The next comparison observes the
        // second Consumer joining the outer load still awaiting its write.
        networkKeyCompared.reset()
        let second = Task { try await pipeline.image(for: request) }
        defer { second.cancel() }
        try await networkKeyCompared.wait()
        releaseInsert.signal()

        let firstResult = try await first.value
        let secondResult = try await second.value

        #expect(firstResult.image === secondResult.image)
        #expect(await client.preparationCount == 2)
        #expect(await client.responseCount == 1)
        #expect(await decoder.decodeCount == 1)
        #expect(await dataStore.insertCount == 1)
        #expect(failures.values.count == 1)
        #expect(failures.values.first?.operation == .write)
        #expect(failures.values.first?.error as? CacheTestFailure == .insert)
    }

    @Test("A cached Decode failure is terminal and preserves caches")
    func cachedDecodeFailureDoesNotFallbackOrMutateCaches() async throws {
        let imageStore = CacheImageStore()
        let cachedData = Data([0x01])
        let dataStore = CacheDataStore<String>(data: cachedData)
        let client = CacheClient(data: Data([0x02]))
        let decoder = CacheDecoder(outcome: .failure(.decode))
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [decoder],
            imageCache: ImageCache(
                keyProvider: StringCacheKeyProvider(),
                store: imageStore,
            ),
            dataCache: ImageDataCache(
                keyProvider: StringCacheKeyProvider(),
                store: dataStore,
            ),
        )

        await #expect(throws: CacheTestFailure.decode) {
            _ = try await pipeline.image(for: cacheRequest())
        }
        #expect(await dataStore.valueCount == 1)
        #expect(await dataStore.insertCount == 0)
        #expect(await dataStore.storedData == cachedData)
        #expect(imageStore.insertCount == 0)
        #expect(await client.preparationCount == 0)
        #expect(await client.responseCount == 0)
        #expect(await decoder.decodeCount == 1)
    }

    @Test("Decoding cached animation data fills the image cache")
    func cachedAnimationDataFillsImageCache() async throws {
        let imageStore = CacheImageStore()
        let dataStore = CacheDataStore<String>(data: Data([0x01]))
        let client = CacheClient(data: Data([0x02]))
        let image = try TestImageFactory.platformImage()
        let container = ImageContainer(
            image: image,
            animation: try cacheAnimation(),
        )
        let decoder = CacheDecoder(outcome: .container(container))
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [decoder],
            imageCache: ImageCache(
                keyProvider: StringCacheKeyProvider(),
                store: imageStore,
            ),
            dataCache: ImageDataCache(
                keyProvider: StringCacheKeyProvider(),
                store: dataStore,
            ),
        )

        let request = try cacheRequest()
        let result = try await pipeline.image(for: request)
        let hit = try await pipeline.image(for: request)

        #expect(result.image === image)
        #expect(result.animation != nil)
        #expect(hit.image === image)
        #expect(hit.animation != nil)
        #expect(await dataStore.valueCount == 1)
        #expect(await dataStore.insertCount == 0)
        #expect(imageStore.insertCount == 1)
        #expect(await client.preparationCount == 0)
        #expect(await client.responseCount == 0)
        #expect(await decoder.decodeCount == 1)
    }

    @Test("A decoded poster writes Data before Memory")
    func posterWritesBothCacheLevels() async throws {
        let imageStore = CacheImageStore()
        let dataStore = CacheDataStore<String>(data: nil)
        let clientData = Data([0x01, 0x02])
        let pipeline = ImagePipeline(
            networkClient: CacheClient(data: clientData),
            decoders: [
                CacheDecoder(outcome: .container(try posterContainer())),
            ],
            imageCache: ImageCache(
                keyProvider: StringCacheKeyProvider(),
                store: imageStore,
            ),
            dataCache: ImageDataCache(
                keyProvider: StringCacheKeyProvider(),
                store: dataStore,
            ),
        )

        _ = try await pipeline.image(for: cacheRequest())

        #expect(await dataStore.insertCount == 1)
        #expect(await dataStore.insertedData == clientData)
        #expect(imageStore.insertCount == 1)
    }

    @Test("An animated result writes both cache levels and keeps its source identity")
    func animatedResultWritesBothCacheLevels() async throws {
        let imageStore = CacheImageStore()
        let dataStore = CacheDataStore<String>(data: nil)
        let clientData = Data([0x01, 0x02])
        let image = try TestImageFactory.platformImage()
        let animation = try cacheAnimation()
        let container = ImageContainer(
            image: image,
            animation: animation,
        )
        let pipeline = ImagePipeline(
            networkClient: CacheClient(data: clientData),
            decoders: [CacheDecoder(outcome: .container(container))],
            imageCache: ImageCache(
                keyProvider: StringCacheKeyProvider(),
                store: imageStore,
            ),
            dataCache: ImageDataCache(
                keyProvider: StringCacheKeyProvider(),
                store: dataStore,
            ),
        )

        let request = try cacheRequest()
        _ = try await pipeline.image(for: request)
        let hit = try await pipeline.image(for: request)

        #expect(hit.image === image)
        let source = try #require(hit.animation)
        #expect(source.instanceIdentity == animation.instanceIdentity)
        #expect(await dataStore.valueCount == 1)
        #expect(await dataStore.insertCount == 1)
        #expect(await dataStore.insertedData == clientData)
        #expect(imageStore.insertCount == 1)
    }

    @Test("Unknown or oversized animation cost leaves the result uncached", arguments: [nil, 64 * 1024 * 1024] as [Int?])
    func animationOutsideMemoryBudgetStillLoads(estimate: Int?) async throws {
        let image = try TestImageFactory.platformImage()
        let animation = try cacheAnimation(estimatedRetainedByteCount: estimate)
        let container = ImageContainer(image: image, animation: animation)
        let caches = try await DefaultImageCaches()
        let pipeline = ImagePipeline(
            networkClient: CacheClient(data: Data([0x01])),
            decoders: [CacheDecoder(outcome: .container(container))],
            imageCache: caches.imageCache,
        )
        let request = try cacheRequest()

        let result = try await pipeline.image(for: request)

        #expect(result.image === image)
        #expect(result.animation != nil)
        #expect(caches.imageCache.value(for: request) == nil)
    }

    @Test("A Network Decode failure writes neither cache")
    func networkDecodeFailureWritesNothing() async throws {
        let imageStore = CacheImageStore()
        let dataStore = CacheDataStore<String>(data: nil)
        let pipeline = ImagePipeline(
            networkClient: CacheClient(data: Data([0x01])),
            decoders: [CacheDecoder(outcome: .failure(.decode))],
            imageCache: ImageCache(
                keyProvider: StringCacheKeyProvider(),
                store: imageStore,
            ),
            dataCache: ImageDataCache(
                keyProvider: StringCacheKeyProvider(),
                store: dataStore,
            ),
        )

        await #expect(throws: CacheTestFailure.decode) {
            _ = try await pipeline.image(for: cacheRequest())
        }
        #expect(await dataStore.insertCount == 0)
        #expect(imageStore.insertCount == 0)
    }

    @Test("A Data insert error is reported and preserves Memory write and delivery")
    func dataInsertErrorPreservesSuccess() async throws {
        let failures = CacheFailureRecorder()
        let expected = try posterContainer()
        let imageStore = CacheImageStore()
        let dataStore = CacheDataStore<String>(
            data: nil,
            insertError: CacheTestFailure.insert,
        )
        let pipeline = ImagePipeline(
            networkClient: CacheClient(data: Data([0x01])),
            decoders: [
                CacheDecoder(outcome: .container(expected)),
            ],
            imageCache: ImageCache(
                keyProvider: StringCacheKeyProvider(),
                store: imageStore,
            ),
            dataCache: ImageDataCache(
                keyProvider: StringCacheKeyProvider(),
                store: dataStore,
            ),
            onDataCacheFailure: failures.record,
        )
        let request = try cacheRequest()

        let container = try await pipeline.image(for: request)

        #expect(container.image === expected.image)
        #expect(await dataStore.insertCount == 1)
        #expect(await dataStore.storedData == nil)
        #expect(imageStore.insertCount == 1)
        #expect(failures.values.count == 1)
        let failure = try #require(failures.values.first)
        #expect(failure.operation == .write)
        #expect(failure.url == request.url)
        #expect(failure.error as? CacheTestFailure == .insert)

        let cached = try await pipeline.image(for: request)
        #expect(cached.image === expected.image)
        #expect(await dataStore.insertCount == 1)
        #expect(failures.values.count == 1)
    }

    @Test("Cancellation during Data insert prevents Memory write and delivery")
    func cancellationDuringDataInsertStopsAfterStoreReturns() async throws {
        let insertStarted = CacheCountEvent(expectedCount: 1)
        let insertTaskCancelled = CacheSignal()
        let insertFinished = CacheSignal()
        let releaseInsert = CacheSignal()
        let imageStore = CacheImageStore()
        let dataStore = CacheDataStore<String>(
            data: nil,
            insertStarted: insertStarted,
            releaseInsert: releaseInsert,
            insertTaskCancellationObserved: insertTaskCancelled,
            insertFinished: insertFinished,
        )
        let decoder = CacheDecoder(
            outcome: .container(try posterContainer()),
        )
        let pipeline = ImagePipeline(
            networkClient: CacheClient(data: Data([0x01])),
            decoders: [decoder],
            imageCache: ImageCache(
                keyProvider: StringCacheKeyProvider(),
                store: imageStore,
            ),
            dataCache: ImageDataCache(
                keyProvider: StringCacheKeyProvider(),
                store: dataStore,
            ),
        )

        let consumer = Task {
            try await pipeline.image(for: cacheRequest())
        }
        defer {
            consumer.cancel()
            releaseInsert.signal()
        }
        try await insertStarted.wait()

        consumer.cancel()
        try await insertTaskCancelled.wait()
        releaseInsert.signal()
        try await insertFinished.wait()

        await #expect(throws: CancellationError.self) {
            _ = try await consumer.value
        }
        #expect(await dataStore.insertCancellationObserved)
        #expect(await dataStore.insertCount == 1)
        #expect(await decoder.decodeCount == 1)
        #expect(imageStore.insertCount == 0)
    }

    @Test("A Memory fill during Client preparation wins the outer recheck")
    func memoryFillDuringClientPreparationSkipsColdNetworkOperation() async throws {
        let image = try TestImageFactory.platformImage()
        let imageStore = CacheImageStore()
        let imageCache = ImageCache(
            keyProvider: StringCacheKeyProvider(),
            store: imageStore,
        )
        let dataStore = CacheDataStore<String>(data: nil)
        let preparationStarted = CacheCountEvent(expectedCount: 1)
        let releasePreparation = CacheSignal()
        let client = CacheClient(
            data: Data([0x01]),
            preparationObserved: preparationStarted,
            releasePreparation: releasePreparation,
        )
        let decoder = CacheDecoder(
            outcome: .container(try posterContainer()),
        )
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [decoder],
            imageCache: imageCache,
            dataCache: ImageDataCache(
                keyProvider: StringCacheKeyProvider(),
                store: dataStore,
            ),
        )
        let request = try cacheRequest()

        let consumer = Task { try await pipeline.image(for: request) }
        defer {
            consumer.cancel()
            releasePreparation.signal()
        }
        try await preparationStarted.wait()

        imageCache.insert(ImageContainer(image: image), for: request)
        releasePreparation.signal()

        let container = try await consumer.value
        #expect(container.image === image)
        #expect(container.animation == nil)
        #expect(await client.preparationCount == 1)
        #expect(await client.responseCount == 0)
        #expect(await decoder.decodeCount == 0)
        #expect(await dataStore.insertCount == 0)
    }

    @Test("A successful static load makes the next request a Memory hit")
    func staticSuccessServesTheNextRequestFromMemory() async throws {
        let imageStore = CacheImageStore()
        let dataStore = CacheDataStore<String>(data: nil)
        let client = CacheClient(data: Data([0x01]))
        let decoder = CacheDecoder(
            outcome: .container(try posterContainer()),
        )
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [decoder],
            imageCache: ImageCache(
                keyProvider: StringCacheKeyProvider(),
                store: imageStore,
            ),
            dataCache: ImageDataCache(
                keyProvider: StringCacheKeyProvider(),
                store: dataStore,
            ),
        )
        let request = try cacheRequest()

        _ = try await pipeline.image(for: request)
        let second = try await pipeline.image(for: request)

        #expect(second.animation == nil)
        #expect(await dataStore.valueCount == 1)
        #expect(await dataStore.insertCount == 1)
        #expect(await client.preparationCount == 1)
        #expect(await client.responseCount == 1)
        #expect(await decoder.decodeCount == 1)
        #expect(imageStore.insertCount == 1)
    }

    @Test("Disabling both caches preserves the Network and Decode path")
    func disabledCachesPreserveExistingPath() async throws {
        let client = CacheClient(data: Data([0x01]))
        let decoder = CacheDecoder(
            outcome: .container(try posterContainer()),
        )
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [decoder],
        )

        let container = try await pipeline.image(for: cacheRequest())

        #expect(container.animation == nil)
        #expect(await client.preparationCount == 1)
        #expect(await client.responseCount == 1)
        #expect(await decoder.decodeCount == 1)
    }

    @Test("The same Data key with different pixel targets splits Cache and Decode work")
    func differentPixelTargetsSplitCachedWork() async throws {
        let lookupsStarted = CacheCountEvent(expectedCount: 2)
        let releaseLookups = CacheSignal()
        let dataStore = CacheDataStore<String>(
            data: Data([0x01]),
            lookupStarted: lookupsStarted,
            releaseLookup: releaseLookups,
        )
        let client = CacheClient(data: Data([0x02]))
        let decoder = CacheDecoder(
            outcome: .container(try posterContainer()),
        )
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [decoder],
            dataCache: ImageDataCache(
                keyProvider: StringCacheKeyProvider(),
                store: dataStore,
            ),
        )
        let firstRequest = try cacheRequest(
            pixelTarget: PixelSize(width: 80, height: 80),
            displayScale: 2,
        )
        let secondRequest = try cacheRequest(
            pixelTarget: PixelSize(width: 160, height: 160),
            displayScale: 2,
        )

        let first = Task { try await pipeline.image(for: firstRequest) }
        let second = Task { try await pipeline.image(for: secondRequest) }
        defer {
            first.cancel()
            second.cancel()
            releaseLookups.signal()
        }

        try await lookupsStarted.wait()
        releaseLookups.signal()
        _ = try await first.value
        _ = try await second.value

        #expect(await dataStore.valueCount == 2)
        #expect(await decoder.decodeCount == 2)
        #expect(
            Set(await decoder.inputs)
                == Set([
                    CacheDecodeInput(
                        pixelTarget: PixelSize(validWidth: 80, height: 80),
                        displayScale: 2,
                    ),
                    CacheDecodeInput(
                        pixelTarget: PixelSize(validWidth: 160, height: 160),
                        displayScale: 2,
                    ),
                ]),
        )
        #expect(await client.preparationCount == 0)
    }

    @Test("Different Data keys share inner Network and Decode while writing both keys")
    func differentDataKeysShareInnerWorkAndWriteIndependently() async throws {
        let dataStore = CacheDataStore<String>(data: nil)
        let client = CacheClient(data: Data([0x01]), identity: .unique())
        let decodeStarted = CacheCountEvent(expectedCount: 1)
        let releaseDecode = CacheSignal()
        let decoder = CacheDecoder(
            outcome: .container(try posterContainer()),
            decodeObserved: decodeStarted,
            releaseDecode: releaseDecode,
        )
        let pipeline = ImagePipeline(
            networkClient: client,
            decoders: [decoder],
            dataCache: ImageDataCache(
                keyProvider: StringCacheKeyProvider(),
                store: dataStore,
            ),
        )
        let firstRequest = try cacheRequest(
            url: URL(string: "https://example.test/first.png")!,
        )
        let secondRequest = try cacheRequest(
            url: URL(string: "https://example.test/second.png")!,
        )

        let first = Task { try await pipeline.image(for: firstRequest) }
        defer {
            first.cancel()
            releaseDecode.signal()
        }
        try await decodeStarted.wait()
        let secondRegistered = CacheSignal()
        await pipeline.networkResources.observeNextDecodeRegistration { secondRegistered.signal() }
        let second = Task { try await pipeline.image(for: secondRequest) }
        defer { second.cancel() }
        try await secondRegistered.wait()
        releaseDecode.signal()

        _ = try await first.value
        _ = try await second.value

        #expect(await client.responseCount == 1)
        #expect(await decoder.decodeCount == 1)
        #expect(await dataStore.insertCount == 2)
        #expect(
            Set(await dataStore.insertedKeys)
                == Set([
                    firstRequest.url.absoluteString,
                    secondRequest.url.absoluteString,
                ]),
        )
    }

    @Test("A complete Load reuses one Image and Data key snapshot")
    func completeLoadReusesEachKeyProviderSnapshot() async throws {
        let imageKeyProbe = CacheKeyProviderProbe()
        let dataKeyProbe = CacheKeyProviderProbe()
        let imageStore = SnapshotImageStore()
        let dataStore = CacheDataStore<Int>(data: nil)
        let pipeline = ImagePipeline(
            networkClient: CacheClient(data: Data([0x01])),
            decoders: [
                CacheDecoder(outcome: .container(try posterContainer())),
            ],
            imageCache: ImageCache(
                keyProvider: SequencedCacheKeyProvider(
                    probe: imageKeyProbe,
                ),
                store: imageStore,
            ),
            dataCache: ImageDataCache(
                keyProvider: SequencedCacheKeyProvider(
                    probe: dataKeyProbe,
                ),
                store: dataStore,
            ),
        )

        _ = try await pipeline.image(for: cacheRequest())

        #expect(imageKeyProbe.callCount == 1)
        #expect(dataKeyProbe.callCount == 1)
        #expect(imageStore.valueKeys.count == 3)
        #expect(Set(imageStore.valueKeys).count == 1)
        #expect(imageStore.insertedKeys.count == 1)
        #expect(imageStore.insertedKeys.first == imageStore.valueKeys.first)
        #expect(await dataStore.valueKeys == [1])
        #expect(await dataStore.insertedKeys == [1])
    }

    @Test("A client's background task can outlive a load without retaining its cache store")
    func backgroundClientTaskReleasesCacheStore() async {
        let release = CacheSignal()
        defer { release.signal() }
        weak var observedStore: CacheImageStore?
        do {
            let store = CacheImageStore()
            observedStore = store
            let pipeline = ImagePipeline(
                networkClient: BackgroundTaskClient(release: release),
                imageCache: ImageCache(store: store),
            )
            await #expect(throws: URLError(.userAuthenticationRequired)) {
                _ = try await pipeline.image(for: featureRequest("account"))
            }
        }
        #expect(observedStore == nil)
    }

    @Test("A nested load with caching disabled uses its own cache scope")
    func nestedLoadIsolatesCacheAccess() async throws {
        let innerRequest = featureRequest("inner")
        let innerClient = CacheClient(data: Data([0x02]))
        let innerImage = try posterContainer()
        let innerPipeline = ImagePipeline(
            networkClient: innerClient,
            decoders: [CacheDecoder(outcome: .container(innerImage))],
        )

        let outerRequest = featureRequest("outer", processors: [
            ImageProcessor(identifier: "nested-image") { _ in
                try await innerPipeline.image(for: innerRequest).image
            },
        ])
        let imageStore = CacheImageStore()
        let imageCache = ImageCache(store: imageStore)
        let dataStore = CacheDataStore<String>(data: nil)
        let outerPipeline = ImagePipeline(
            networkClient: CacheClient(data: Data([0x01])),
            decoders: [CacheDecoder(outcome: .container(try posterContainer()))],
            imageCache: imageCache,
            dataCache: ImageDataCache(store: dataStore),
        )

        let result = try await outerPipeline.image(for: outerRequest)

        #expect(result.image === innerImage.image)
        #expect(await innerClient.responseCount == 1)
        #expect(await dataStore.valueKeys == [outerRequest.url.absoluteString])
        #expect(await dataStore.insertedKeys == [outerRequest.url.absoluteString])
        #expect(imageStore.insertCount == 1)
        #expect(imageCache.value(for: outerRequest)?.image === innerImage.image)
    }

    @Test("One ImageCache endpoint is one compatible Decode result domain")
    func compatiblePipelinesShareOneImageCacheEndpoint() async throws {
        let store = CacheImageStore()
        let cache = ImageCache(
            keyProvider: StringCacheKeyProvider(),
            store: store,
        )
        let firstClient = CacheClient(data: Data([0x01]))
        let secondClient = CacheClient(data: Data([0x02]))
        let image = try TestImageFactory.platformImage()
        let firstDecoder = CacheDecoder(
            outcome: .container(
                ImageContainer(image: image),
            ),
        )
        let secondDecoder = CacheDecoder(
            outcome: .container(try posterContainer()),
        )
        let firstPipeline = ImagePipeline(
            networkClient: firstClient,
            decoders: [firstDecoder],
            imageCache: cache,
        )
        let secondPipeline = ImagePipeline(
            networkClient: secondClient,
            decoders: [secondDecoder],
            imageCache: cache,
        )
        let request = try cacheRequest()

        let first = try await firstPipeline.image(for: request)
        let second = try await secondPipeline.image(for: request)

        #expect(first.image === image)
        #expect(second.image === image)
        #expect(await firstDecoder.decodeCount == 1)
        #expect(await secondDecoder.decodeCount == 0)
        #expect(await firstClient.responseCount == 1)
        #expect(await secondClient.preparationCount == 0)
    }

    @Test("Namespaced resource keys isolate incompatible cached values")
    func namespacedEndpointsIsolateKeyedAccess() async throws {
        let store = TestImageStore<ImageCacheKey<NamespacedCacheKey>>()
        let firstCache = ImageCache(
            keyProvider: NamespacedCacheKeyProvider(namespace: "first"),
            store: store,
        )
        let secondCache = ImageCache(
            keyProvider: NamespacedCacheKeyProvider(namespace: "second"),
            store: store,
        )
        let firstClient = CacheClient(data: Data([0x01]))
        let secondClient = CacheClient(data: Data([0x02]))
        let firstImage = try TestImageFactory.platformImage(width: 1, height: 1)
        let secondImage = try TestImageFactory.platformImage(width: 2, height: 2)
        let firstDecoder = CacheDecoder(
            outcome: .container(
                ImageContainer(image: firstImage),
            ),
        )
        let secondDecoder = CacheDecoder(
            outcome: .container(
                ImageContainer(image: secondImage),
            ),
        )
        let firstPipeline = ImagePipeline(
            networkClient: firstClient,
            decoders: [firstDecoder],
            imageCache: firstCache,
        )
        let secondPipeline = ImagePipeline(
            networkClient: secondClient,
            decoders: [secondDecoder],
            imageCache: secondCache,
        )
        let request = try cacheRequest()

        let first = try await firstPipeline.image(for: request)
        let second = try await secondPipeline.image(for: request)
        let firstHit = try await firstPipeline.image(for: request)
        let secondHit = try await secondPipeline.image(for: request)

        #expect(first.image === firstImage)
        #expect(second.image === secondImage)
        #expect(firstHit.image === firstImage)
        #expect(secondHit.image === secondImage)
        #expect(await firstDecoder.decodeCount == 1)
        #expect(await secondDecoder.decodeCount == 1)
        #expect(await firstClient.responseCount == 1)
        #expect(await secondClient.responseCount == 1)
        #expect(store.keys.count == 2)
        #expect(
            Set(store.keys.map(\.resourceKey.namespace))
                == Set(["first", "second"]),
        )
    }
}

private func cacheRequest(
    url: URL = URL(string: "https://example.test/cache-image.png")!,
    pixelTarget: PixelSize? = nil,
    displayScale: CGFloat = 2,
) throws -> ImageRequest {
    try ImageRequest(
        url: url,
        pixelTarget: pixelTarget,
        displayScale: displayScale,
    )
}

private func posterContainer() throws -> ImageContainer {
    ImageContainer(
        image: try TestImageFactory.platformImage(),
    )
}

private struct StringCacheKeyProvider: CacheKeyProviding {
    func key(for input: URL) -> String {
        input.absoluteString
    }
}

private struct ConstantCacheKeyProvider<Key: Hashable & Sendable>: CacheKeyProviding {
    let key: Key

    func key(for input: URL) -> Key {
        key
    }
}

private struct NamespacedCacheKeyProvider: CacheKeyProviding {
    let namespace: String

    func key(for input: URL) -> NamespacedCacheKey {
        NamespacedCacheKey(namespace: namespace, resource: input.absoluteString)
    }
}

private struct NamespacedCacheKey: Hashable, Sendable {
    let namespace: String
    let resource: String
}

private struct ObservedCacheKeyProvider: CacheKeyProviding {
    let comparisonObserved: CacheSignal

    func key(for input: URL) -> ObservedCacheKey {
        ObservedCacheKey(
            value: input.absoluteString,
            comparisonObserved: comparisonObserved,
        )
    }
}

private struct ObservedCacheKey: Hashable, Sendable {
    let value: String
    let comparisonObserved: CacheSignal

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.comparisonObserved.signal()
        rhs.comparisonObserved.signal()
        return lhs.value == rhs.value
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(value)
    }
}

private struct ObservedCacheNetworkIdentity: Hashable, Sendable {
    let value: Int
    let comparisonObserved: CacheSignal

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.comparisonObserved.signal()
        rhs.comparisonObserved.signal()
        return lhs.value == rhs.value
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(value)
    }
}

private struct SequencedCacheKeyProvider: CacheKeyProviding {
    let probe: CacheKeyProviderProbe

    func key(for input: URL) -> Int {
        probe.nextKey()
    }
}

private final class CacheKeyProviderProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var callCountStorage = 0

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return callCountStorage
    }

    func nextKey() -> Int {
        lock.lock()
        defer { lock.unlock() }
        callCountStorage += 1
        return callCountStorage
    }
}

private final class CacheImageStore: ImageStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [ImageCacheKey<String>: ImageContainer] = [:]
    private var valueCountStorage = 0
    private var insertCountStorage = 0

    var valueCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return valueCountStorage
    }

    var insertCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return insertCountStorage
    }

    func value(for key: ImageCacheKey<String>) -> ImageContainer? {
        lock.lock()
        defer { lock.unlock() }
        valueCountStorage += 1
        return values[key]
    }

    func insert(_ container: ImageContainer, for key: ImageCacheKey<String>) {
        lock.lock()
        defer { lock.unlock() }
        insertCountStorage += 1
        values[key] = container
    }

    func removeValue(for key: ImageCacheKey<String>) {
        lock.lock()
        defer { lock.unlock() }
        values.removeValue(forKey: key)
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        values.removeAll()
    }

    func resetObservations() {
        lock.lock()
        defer { lock.unlock() }
        valueCountStorage = 0
        insertCountStorage = 0
    }
}

private final class SnapshotImageStore: ImageStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var valueKeysStorage: [ImageCacheKey<Int>] = []
    private var insertedKeysStorage: [ImageCacheKey<Int>] = []

    var valueKeys: [ImageCacheKey<Int>] {
        lock.lock()
        defer { lock.unlock() }
        return valueKeysStorage
    }

    var insertedKeys: [ImageCacheKey<Int>] {
        lock.lock()
        defer { lock.unlock() }
        return insertedKeysStorage
    }

    func value(for key: ImageCacheKey<Int>) -> ImageContainer? {
        lock.lock()
        defer { lock.unlock() }
        valueKeysStorage.append(key)
        return nil
    }

    func insert(_ container: ImageContainer, for key: ImageCacheKey<Int>) {
        lock.lock()
        defer { lock.unlock() }
        insertedKeysStorage.append(key)
    }

    func removeValue(for key: ImageCacheKey<Int>) {}

    func removeAll() {}
}

private actor CacheDataStore<Key: Hashable & Sendable>: ImageDataStoring {
    private var data: Data?
    private let lookupError: (any Error)?
    private let insertError: (any Error)?
    private let lookupStarted: CacheCountEvent?
    private let releaseLookup: CacheSignal?
    private let lookupTaskCancellationObserved: CacheSignal?
    private let lookupFinished: CacheSignal?
    private let insertStarted: CacheCountEvent?
    private let releaseInsert: CacheSignal?
    private let insertTaskCancellationObserved: CacheSignal?
    private let insertFinished: CacheSignal?

    private(set) var valueCount = 0
    private(set) var insertCount = 0
    private(set) var insertedData: Data?
    private(set) var valueKeys: [Key] = []
    private(set) var insertedKeys: [Key] = []
    private(set) var lookupCancellationObserved = false
    private(set) var insertCancellationObserved = false

    var storedData: Data? { data }

    init(
        data: Data?,
        lookupError: (any Error)? = nil,
        insertError: (any Error)? = nil,
        lookupStarted: CacheCountEvent? = nil,
        releaseLookup: CacheSignal? = nil,
        lookupTaskCancellationObserved: CacheSignal? = nil,
        lookupFinished: CacheSignal? = nil,
        insertStarted: CacheCountEvent? = nil,
        releaseInsert: CacheSignal? = nil,
        insertTaskCancellationObserved: CacheSignal? = nil,
        insertFinished: CacheSignal? = nil,
    ) {
        self.data = data
        self.lookupError = lookupError
        self.insertError = insertError
        self.lookupStarted = lookupStarted
        self.releaseLookup = releaseLookup
        self.lookupTaskCancellationObserved = lookupTaskCancellationObserved
        self.lookupFinished = lookupFinished
        self.insertStarted = insertStarted
        self.releaseInsert = releaseInsert
        self.insertTaskCancellationObserved = insertTaskCancellationObserved
        self.insertFinished = insertFinished
    }

    func value(for key: Key) async throws -> Data? {
        valueCount += 1
        valueKeys.append(key)
        if let lookupStarted {
            await lookupStarted.signal()
        }
        if let releaseLookup {
            await withTaskCancellationHandler {
                await releaseLookup.waitIgnoringCancellation()
            } onCancel: {
                lookupTaskCancellationObserved?.signal()
            }
        }
        lookupCancellationObserved = Task.isCancelled
        lookupFinished?.signal()
        if let lookupError {
            throw lookupError
        }
        return data
    }

    func insert(_ data: Data, for key: Key) async throws {
        insertCount += 1
        insertedData = data
        insertedKeys.append(key)
        if let insertStarted {
            await insertStarted.signal()
        }
        if let releaseInsert {
            await withTaskCancellationHandler {
                await releaseInsert.waitIgnoringCancellation()
            } onCancel: {
                insertTaskCancellationObserved?.signal()
            }
        }
        insertCancellationObserved = Task.isCancelled
        if let insertError {
            throw insertError
        }
        self.data = data
        insertFinished?.signal()
    }

    func removeValue(for key: Key) async throws {
        data = nil
    }

    func removeAll() async throws {
        data = nil
    }
}

private struct BackgroundTaskClient: NetworkClient {
    let release: CacheSignal

    func request(for url: URL) throws -> NetworkRequest {
        Task { [release] in await release.waitIgnoringCancellation() }
        throw URLError(.userAuthenticationRequired)
    }
}

private actor CacheClient: NetworkClient {
    nonisolated let preparationObserved: CacheCountEvent?
    nonisolated let releasePreparation: CacheSignal?
    nonisolated let releaseResponse: CacheSignal?

    private let data: Data
    private let identity: NetworkRequest.Identity?
    private(set) var preparationCount = 0
    private(set) var responseCount = 0

    init(
        data: Data,
        identity: NetworkRequest.Identity? = nil,
        preparationObserved: CacheCountEvent? = nil,
        releasePreparation: CacheSignal? = nil,
        releaseResponse: CacheSignal? = nil,
    ) {
        self.data = data
        self.identity = identity
        self.preparationObserved = preparationObserved
        self.releasePreparation = releasePreparation
        self.releaseResponse = releaseResponse
    }

    func request(for url: URL) async -> NetworkRequest {
        preparationCount += 1
        if let preparationObserved {
            await preparationObserved.signal()
        }
        if let releasePreparation {
            await releasePreparation.waitIgnoringCancellation()
        }
        return NetworkRequest(
            identity: identity ?? NetworkRequest.Identity(url),
        ) { [self] in
            try await response(url: url)
        }
    }

    private func response(url: URL) async throws -> NetworkResponse {
        responseCount += 1
        if let releaseResponse {
            await releaseResponse.waitIgnoringCancellation()
        }
        try Task.checkCancellation()
        return NetworkResponse(data: data, urlResponse: nil)
    }
}

private struct CacheDecodeInput: Hashable, Sendable {
    let pixelTarget: PixelSize?
    let displayScale: CGFloat
}

private enum CacheDecoderOutcome: Sendable {
    case container(ImageContainer)
    case failure(CacheTestFailure)
}

private actor CacheDecoder: ImageDecoding {
    private let outcome: CacheDecoderOutcome
    private let decodeObserved: CacheCountEvent?
    private let releaseDecode: CacheSignal?
    private(set) var inputs: [CacheDecodeInput] = []

    var decodeCount: Int { inputs.count }

    init(
        outcome: CacheDecoderOutcome,
        decodeObserved: CacheCountEvent? = nil,
        releaseDecode: CacheSignal? = nil,
    ) {
        self.outcome = outcome
        self.decodeObserved = decodeObserved
        self.releaseDecode = releaseDecode
    }

    func decode(
        _ data: Data,
        pixelTarget: PixelSize?,
        displayScale: CGFloat,
    ) async throws -> ImageContainer? {
        inputs.append(
            CacheDecodeInput(
                pixelTarget: pixelTarget,
                displayScale: displayScale,
            ),
        )
        if let decodeObserved {
            await decodeObserved.signal()
        }
        if let releaseDecode {
            await releaseDecode.waitIgnoringCancellation()
        }
        return switch outcome {
        case let .container(container):
            container
        case let .failure(error):
            throw error
        }
    }
}

private func cacheAnimation(estimatedRetainedByteCount: Int? = nil) throws -> ImageAnimation {
    try ImageAnimation(
        frameDurations: [.milliseconds(100), .milliseconds(100)],
        repetition: .infinite,
        estimatedRetainedByteCount: estimatedRetainedByteCount,
    ) {
        EmptyCacheAnimationFrameReader()
    }
}

private actor EmptyCacheAnimationFrameReader: ImageFrameReader {
    func frame(at index: Int) throws -> PlatformImage {
        throw ImageAnimationError.frameIndexOutOfBounds(
            index: index,
            frameCount: 2,
        )
    }
}

private enum CacheTestFailure: Error, Equatable, Sendable {
    case lookup
    case decode
    case insert
}

private final class CacheFailureRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var failures: [ImageDataCacheFailure] = []

    var values: [ImageDataCacheFailure] {
        lock.lock()
        defer { lock.unlock() }
        return failures
    }

    func record(_ failure: ImageDataCacheFailure) {
        lock.lock()
        defer { lock.unlock() }
        failures.append(failure)
    }
}

private final class CacheSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var isSignalled = false
    private var continuations: [
        UUID: CheckedContinuation<Void, Never>
    ] = [:]

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        precondition(continuations.isEmpty)
        isSignalled = false
    }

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

private actor CacheCountEvent {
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

    private func cancelWaiter(_ identity: UUID) {
        waiters.removeValue(forKey: identity)?.resume()
    }
}
