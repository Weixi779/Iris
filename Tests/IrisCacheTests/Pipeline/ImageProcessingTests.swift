//
//  ImageProcessingTests.swift
//  IrisCacheTests
//
//  Created by weixi on 2026/9/12.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics
import Foundation
@testable import Iris
import IrisCache
import IrisTestSupport
import Testing

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@Suite("Image processing", .timeLimit(.minutes(1)))
struct ImageProcessingTests {
    @Test("A processor cannot return a standard platform animation as a static result")
    func animatedOutputIsRejected() async throws {
        let animation: PlatformImage
        #if canImport(UIKit)
        animation = try #require(UIImage.animatedImage(with: [
            TestImageFactory.platformImage(width: 1, height: 1),
            TestImageFactory.platformImage(width: 2, height: 2),
        ], duration: 0.2))
        #else
        animation = try #require(NSImage(data: TestImageFactory.animatedGIF()))
        #endif
        let processor = ImageProcessor(identifier: "test.dynamic-output") { _ in animation }
        let provider = FeatureProvider(data: try TestImageFactory.encodedImage(width: 8, height: 4))
        let pipeline = ImagePipeline(networkProvider: provider)
        await #expect {
            _ = try await pipeline.image(for: featureRequest("dynamic-output", processors: [processor]))
        } throws: {
            guard case ImageProcessingError.animatedOutput(let identifier) = $0 else { return false }
            return identifier == processor.identifier
        }
    }

    @Test("A processor's cancellation remains cancellation rather than a processing failure")
    func processorCancellation() async throws {
        let processor = ImageProcessor(identifier: "test.cancellation") { _ in throw CancellationError() }
        let pipeline = ImagePipeline(networkProvider: FeatureProvider(
            data: try TestImageFactory.encodedImage(width: 8, height: 4),
        ))
        await #expect(throws: CancellationError.self) {
            _ = try await pipeline.image(for: featureRequest("cancel-operation", processors: [processor]))
        }
    }

    @Test("Processing runs in order after target decoding and a memory hit skips the chain")
    func orderedProcessing() async throws {
        let calls = FeatureCalls()
        let intermediate = try TestImageFactory.platformImage(width: 1, height: 1)
        let final = try TestImageFactory.platformImage(width: 2, height: 1)
        let processors = [
            ImageProcessor(identifier: "test.first.v1") { image in
                let size = try TestImageFactory.pixelSize(of: image)
                #expect(size == CGSize(width: 4, height: 2))
                await calls.record("first")
                return intermediate
            },
            ImageProcessor(identifier: "test.second.v1") { image in
                #expect(image === intermediate)
                await calls.record("second")
                return final
            },
        ]
        let caches = try await DefaultImageCaches()
        let provider = FeatureProvider(data: try TestImageFactory.encodedImage(width: 8, height: 4))
        let pipeline = ImagePipeline(networkProvider: provider, imageCache: caches.imageCache)
        let request = try ImageRequest(
            url: featureRequest("ordered").url,
            pixelTarget: PixelSize(width: 4, height: 4),
            displayScale: 2,
            processors: processors,
        )

        #expect(try await pipeline.image(for: request).image === final)
        #expect(try await pipeline.image(for: request).image === final)
        #expect(await calls.names == ["first", "second"])
        #expect(await provider.started.names.count == 1)
    }

    @Test("Processor order and identity separate memory results while preserving original data")
    func cacheVariants() async throws {
        let firstImage = try TestImageFactory.platformImage(width: 1, height: 1)
        let secondImage = try TestImageFactory.platformImage(width: 2, height: 2)
        let first = ImageProcessor(identifier: "a") { _ in firstImage }
        let second = ImageProcessor(identifier: "b") { _ in secondImage }
        let combined = ImageProcessor(identifier: "a|b") { _ in firstImage }
        let imageStore = TestImageStore<ImageCacheKey<String>>()
        let imageCache = ImageCache(store: imageStore)
        let dataCache = ImageDataCache(store: TestImageDataStore<String>())
        let data = try TestImageFactory.encodedImage(width: 8, height: 4)
        let provider = FeatureProvider(data: data)
        let pipeline = ImagePipeline(networkProvider: provider, imageCache: imageCache, dataCache: dataCache)
        let original = featureRequest("variants")
        let requests = [original, featureRequest("variants", processors: [first]),
                        featureRequest("variants", processors: [second]),
                        featureRequest("variants", processors: [first, second]),
                        featureRequest("variants", processors: [second, first]),
                        featureRequest("variants", processors: [combined])]
        for request in requests { _ = try await pipeline.image(for: request) }

        #expect(imageStore.keys.count == requests.count)
        #expect(imageCache.value(for: requests[3]) === secondImage)
        #expect(imageCache.value(for: requests[4]) === firstImage)
        #expect(await provider.started.names.count == 1)
        #expect(try await dataCache.value(for: original.url) == data)
        #expect(Set(requests).count == requests.count)
        #expect(first == ImageProcessor(identifier: "a") { _ in firstImage })
    }

    @Test("Processing failure preserves decoded source bytes but never admits a final image")
    func failurePreservesData() async throws {
        let calls = FeatureCalls()
        let failing = ImageProcessor(identifier: "test.failure") { _ in throw FeatureFailure.expected }
        let skipped = ImageProcessor(identifier: "test.skipped") { image in
            await calls.record("unexpected")
            return image
        }
        let caches = try await DefaultImageCaches()
        let disk = ImageDataCache(store: TestImageDataStore<String>())
        let data = try TestImageFactory.encodedImage(width: 8, height: 4)
        let provider = FeatureProvider(data: data)
        let pipeline = ImagePipeline(networkProvider: provider, imageCache: caches.imageCache, dataCache: disk)
        let request = featureRequest("failure", processors: [failing, skipped])

        await #expect {
            _ = try await pipeline.image(for: request)
        } throws: {
            guard case ImageProcessingError.failed(let identifier, let error) = $0 else { return false }
            return identifier == failing.identifier && error is FeatureFailure
        }
        #expect(caches.imageCache.value(for: request) == nil)
        #expect(try await disk.value(for: request.url) == data)
        _ = try await pipeline.image(for: featureRequest("failure"))
        #expect(await provider.started.names.count == 1)
        #expect(await calls.names.isEmpty)
    }

    @Test("Animation remains animated without processors and is explicitly rejected with them")
    func animationContract() async throws {
        let calls = FeatureCalls()
        let disk = ImageDataCache(store: TestImageDataStore<String>())
        let provider = FeatureProvider(data: try TestImageFactory.animatedGIF())
        let pipeline = ImagePipeline(networkProvider: provider, dataCache: disk)
        let processor = ImageProcessor(identifier: "test.animation") { image in
            await calls.record("unexpected")
            return image
        }
        await #expect {
            _ = try await pipeline.image(for: featureRequest("animation", processors: [processor]))
        } throws: {
            if case ImageProcessingError.unsupportedAnimation = $0 { true } else { false }
        }
        let original = try await pipeline.image(for: featureRequest("animation"))
        if case .animated = original.animation {} else { Issue.record("Animation was flattened") }
        #expect(await provider.started.names.count == 1)
        #expect(await calls.names.isEmpty)
    }

    @Test("Equal concurrent requests share processing without a configured cache")
    func equalRequestsCoalesce() async throws {
        let release = TestGate()
        let compared = TestGate()
        let calls = FeatureCalls()
        let provider = FeatureProvider(
            data: try TestImageFactory.encodedImage(width: 8, height: 4),
            release: release,
            compared: compared,
        )
        let pipeline = ImagePipeline(networkProvider: provider)
        let processor = ImageProcessor(identifier: "test.shared") { image in
            await calls.record("process")
            return image
        }
        let request = featureRequest("shared", processors: [processor])
        let first = Task { try await pipeline.image(for: request) }
        await provider.started.wait(for: 1)
        let second = Task { try await pipeline.image(for: request) }
        await compared.wait()
        await release.open()
        let a = try await first.value
        let b = try await second.value

        #expect(a.image === b.image)
        #expect(await calls.names == ["process"])
        #expect(await provider.started.names.count == 1)
    }

    @Test("Different processing chains are never merged when caching is disabled")
    func differentChainsDoNotCoalesce() async throws {
        let calls = FeatureCalls()
        let release = TestGate()
        let provider = FeatureProvider(data: try TestImageFactory.encodedImage(width: 8, height: 4))
        let pipeline = ImagePipeline(networkProvider: provider)
        let first = ImageProcessor(identifier: "first") { image in
            await calls.record("first")
            await release.wait()
            return image
        }
        let second = ImageProcessor(identifier: "second") { image in
            await calls.record("second")
            await release.wait()
            return image
        }
        let a = Task { try await pipeline.image(for: featureRequest("separate", processors: [first])) }
        await calls.wait(for: 1)
        let b = Task { try await pipeline.image(for: featureRequest("separate", processors: [second])) }
        await calls.wait(for: 2)
        await release.open()
        _ = try await (a.value, b.value)
        #expect(Set(await calls.names) == ["first", "second"])
    }

    @Test("Cancellation during processing stops the remaining chain and final cache admission")
    func cancellationDuringProcessing() async throws {
        let calls = FeatureCalls()
        let release = TestGate()
        let finished = TestGate()
        let cancelled = TestGate()
        let caches = try await DefaultImageCaches()
        let provider = FeatureProvider(data: try TestImageFactory.encodedImage(width: 8, height: 4))
        let pipeline = ImagePipeline(networkProvider: provider, imageCache: caches.imageCache)
        let processor = ImageProcessor(identifier: "test.cancel") { image in
            await withTaskCancellationHandler {
                await calls.record("entered")
                await release.wait()
                await finished.open()
                return image
            } onCancel: {
                Task { await cancelled.open() }
            }
        }
        let trailing = ImageProcessor(identifier: "test.trailing") { image in
            await calls.record("unexpected")
            return image
        }
        let request = featureRequest("cancel", processors: [processor, trailing])
        let task = Task { try await pipeline.image(for: request) }
        await calls.wait(for: 1)
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        await cancelled.wait()
        await release.open()
        await finished.wait()
        #expect(caches.imageCache.value(for: request) == nil)
        #expect(await calls.names == ["entered"])
    }
}
