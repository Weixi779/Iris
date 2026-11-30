//
//  ImagePrefetchTests.swift
//  IrisCacheTests
//
//  Created by weixi on 2026/9/12.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import Iris
import IrisCache
import IrisTestSupport
import Testing

@Suite("Image prefetch", .timeLimit(.minutes(1)))
struct ImagePrefetchTests {
    @Test("A batch deduplicates requests, bounds active loads and preserves result order")
    func boundedBatch() async throws {
        let release = TestGate()
        let provider = FeatureProvider(
            data: try TestImageFactory.encodedImage(width: 8, height: 4),
            release: release,
        )
        let caches = try await DefaultImageCaches()
        let pipeline = ImagePipeline(networkProvider: provider, imageCache: caches.imageCache)
        let requests = (0..<5).map { featureRequest("bounded-\($0)") }
        let task = Task { try await pipeline.prefetch(requests + [requests[0]], maxConcurrentRequestCount: 2) }
        await provider.started.wait(for: 2)
        #expect(await provider.active == 2)
        #expect(await provider.started.names.count == 2)
        await release.open()
        let results = try await task.value

        #expect(results.map(\.request) == requests)
        #expect(await provider.peakActive <= 2)
        #expect(await provider.started.names.count == 5)
        for result in results { try result.result.get() }
        for request in requests { #expect(caches.imageCache.value(for: request) != nil) }
    }

    @Test("One failed image is reported while the rest of the batch completes")
    func partialFailure() async throws {
        let requests = (0..<3).map { featureRequest("result-\($0)") }
        let provider = FeatureProvider(
            data: try TestImageFactory.encodedImage(width: 8, height: 4),
            failures: [requests[1].url],
        )
        let pipeline = ImagePipeline(networkProvider: provider)
        let results = try await pipeline.prefetch(requests, maxConcurrentRequestCount: 1)

        #expect(results.map(\.request) == requests)
        try results[0].result.get()
        #expect(throws: FeatureFailure.self) { try results[1].result.get() }
        try results[2].result.get()
        #expect(await provider.started.names.count == 3)
    }

    @Test("Prefetched processing variants are reused by visible loads")
    func processedCacheWarmup() async throws {
        let calls = FeatureCalls()
        let processor = ImageProcessor(identifier: "prefetch.variant") { image in
            await calls.record("processed")
            return image
        }
        let processed = featureRequest("variant", processors: [processor])
        let original = featureRequest("variant")
        let caches = try await DefaultImageCaches()
        let disk = ImageDataCache(store: TestImageDataStore<String>())
        let provider = FeatureProvider(data: try TestImageFactory.encodedImage(width: 8, height: 4))
        let pipeline = ImagePipeline(networkProvider: provider, imageCache: caches.imageCache, dataCache: disk)
        let results = try await pipeline.prefetch([processed, processed, original], maxConcurrentRequestCount: 1)
        #expect(results.map(\.request) == [processed, original])
        for result in results { try result.result.get() }
        _ = try await pipeline.image(for: processed)

        #expect(await calls.names == ["processed"])
        #expect(await provider.started.names.count == 1)
        #expect(caches.imageCache.value(for: processed) != nil)
        #expect(caches.imageCache.value(for: original) != nil)
    }

    @Test("Cancelling a batch stops queued requests and cancels its active consumer")
    func batchCancellation() async throws {
        let release = TestGate()
        let provider = FeatureProvider(
            data: try TestImageFactory.encodedImage(width: 8, height: 4),
            release: release,
        )
        let pipeline = ImagePipeline(networkProvider: provider)
        let requests = (0..<3).map { featureRequest("cancel-\($0)") }
        let task = Task { try await pipeline.prefetch(requests, maxConcurrentRequestCount: 1) }
        await provider.started.wait(for: 1)
        task.cancel()

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        await provider.cancelled.wait()
        await release.open()
        #expect(await provider.started.names == [requests[0].url.absoluteString])
    }

    @Test("Cancelling prefetch preserves a visible consumer of the same shared load")
    func cancellationPreservesVisibleLoad() async throws {
        let release = TestGate()
        let compared = TestGate()
        let provider = FeatureProvider(
            data: try TestImageFactory.encodedImage(width: 8, height: 4),
            release: release,
            compared: compared,
        )
        let pipeline = ImagePipeline(networkProvider: provider)
        let request = featureRequest("visible")
        let prefetch = Task { try await pipeline.prefetch([request]) }
        await provider.started.wait(for: 1)
        let visible = Task { try await pipeline.image(for: request) }
        await compared.wait()
        prefetch.cancel()
        await #expect(throws: CancellationError.self) { _ = try await prefetch.value }
        await release.open()

        _ = try await visible.value
        #expect(await provider.started.names.count == 1)
    }

    @Test("An empty batch succeeds and an invalid concurrency limit is rejected")
    func emptyAndInvalidBatch() async throws {
        let provider = FeatureProvider(data: Data())
        let pipeline = ImagePipeline(networkProvider: provider)
        #expect(try await pipeline.prefetch([]).isEmpty)
        await #expect(throws: ImagePrefetchError.invalidMaxConcurrentRequestCount) {
            _ = try await pipeline.prefetch([featureRequest("invalid")], maxConcurrentRequestCount: 0)
        }
        #expect(await provider.started.names.isEmpty)
    }

    @Test("Cancellation before prefetch performs no loading")
    func preCancelledBatch() async throws {
        let provider = FeatureProvider(data: Data())
        let pipeline = ImagePipeline(networkProvider: provider)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await pipeline.prefetch([featureRequest("cancelled")])
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(await provider.started.names.isEmpty)
    }
}
