//
//  ImageCacheTests.swift
//  IrisCacheTests
//
//  Created by weixi on 2026/8/9.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics
import Foundation
@testable import Iris
@testable import IrisCache
import IrisTestSupport
import Testing

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@Suite("Image cache")
struct ImageCacheTests {
    @Test("A configured cache can be used independently")
    func directAPI() throws {
        let store = TestImageStore<ImageCacheKey<String>>()
        let cache = ImageCache(store: store)
        let request = try request()
        let image = try TestImageFactory.platformImage()

        #expect(cache.value(for: request) == nil)

        cache.insert(ImageContainer(image: image, animation: .poster), for: request)
        let cached = try #require(cache.value(for: request))
        #expect(cached.image === image)

        cache.removeValue(for: request)
        #expect(cache.value(for: request) == nil)

        cache.insert(ImageContainer(image: image, animation: .poster), for: request)
        cache.removeAll()
        #expect(cache.value(for: request) == nil)
    }

    @Test("Iris appends the pixel target and display scale to the resource key")
    func completeImageKey() throws {
        let store = TestImageStore<ImageCacheKey<String>>()
        let cache = ImageCache(store: store)
        let image = try TestImageFactory.platformImage()
        let original = try request(
            pixelTarget: PixelSize(width: 40, height: 20),
            scale: 2,
        )
        let differentTarget = try request(
            pixelTarget: PixelSize(width: 60, height: 20),
            scale: 2,
        )
        let differentScale = try request(
            pixelTarget: PixelSize(width: 40, height: 20),
            scale: 3,
        )

        cache.insert(ImageContainer(image: image, animation: .poster), for: original)

        #expect(cache.value(for: differentTarget) == nil)
        #expect(cache.value(for: differentScale) == nil)
        let key = try #require(store.keys.first)
        #expect(key.resourceKey == original.url.absoluteString)
        #expect(key.pixelTarget == original.pixelTarget)
        #expect(key.displayScale == 2)
    }

    @Test("One access uses one immutable key snapshot")
    func keySnapshot() throws {
        let provider = CountingURLCacheKeyProvider { $0.absoluteString }
        let store = TestImageStore<ImageCacheKey<String>>()
        let cache = ImageCache(keyProvider: provider, store: store)
        let access = cache.access(for: try request())
        let image = try TestImageFactory.platformImage()

        #expect(provider.callCount == 1)
        #expect(access.value() == nil)
        access.insert(ImageContainer(image: image, animation: .poster))
        #expect(access.value()?.image === image)
        access.removeValue()
        #expect(provider.callCount == 1)
    }

    @Test("removeAll clears every namespace in the configured Store")
    func removeAllClearsConfiguredStore() throws {
        let store = TestImageStore<
            ImageCacheKey<TestNamespacedURLCacheKey>,
        >()
        let firstCache = ImageCache(
            keyProvider: TestNamespacedURLCacheKeyProvider(
                namespace: "first",
            ),
            store: store,
        )
        let secondCache = ImageCache(
            keyProvider: TestNamespacedURLCacheKeyProvider(
                namespace: "second",
            ),
            store: store,
        )
        let request = try request()
        let firstImage = try TestImageFactory.platformImage(
            width: 1,
            height: 1,
        )
        let secondImage = try TestImageFactory.platformImage(
            width: 2,
            height: 2,
        )

        firstCache.insert(ImageContainer(image: firstImage, animation: .poster), for: request)
        secondCache.insert(ImageContainer(image: secondImage, animation: .poster), for: request)

        #expect(firstCache.value(for: request)?.image === firstImage)
        #expect(secondCache.value(for: request)?.image === secondImage)

        firstCache.removeAll()

        #expect(firstCache.value(for: request) == nil)
        #expect(secondCache.value(for: request) == nil)
        #expect(store.keys.isEmpty)
    }

    @Test("A standard platform animation is not admitted")
    func animatedInsertIsRejected() throws {
        let store = TestImageStore<ImageCacheKey<String>>()
        let cache = ImageCache(store: store)
        let request = try request()
        let animation = try standardPlatformAnimation()

        cache.insert(ImageContainer(image: animation, animation: .poster), for: request)

        #expect(store.keys.isEmpty)
        #expect(cache.value(for: request) == nil)
    }

    @Test("A standard platform animation already in a Store is a miss")
    func storedAnimationIsRejectedOnRead() throws {
        let store = TestImageStore<ImageCacheKey<String>>()
        let cache = ImageCache(store: store)
        let request = try request()
        let key = ImageCacheKey(
            resourceKey: request.url.absoluteString,
            pixelTarget: request.pixelTarget,
            displayScale: request.displayScale,
        )

        store.insert(ImageContainer(image: try standardPlatformAnimation(), animation: .poster), for: key)

        #expect(store.keys == [key])
        #expect(cache.value(for: request) == nil)
    }

    #if !canImport(UIKit) && canImport(AppKit)
    @Test("Multiple static AppKit representations are admitted")
    func multipleStaticRepresentationsAreNotAnimation() throws {
        let store = TestImageStore<ImageCacheKey<String>>()
        let cache = ImageCache(store: store)
        let request = try request()
        let image = NSImage(size: CGSize(width: 2, height: 2))
        let first = NSBitmapImageRep(
            cgImage: try TestImageFactory.cgImage(
                width: 1,
                height: 1,
                color: .red,
            ),
        )
        let second = NSBitmapImageRep(
            cgImage: try TestImageFactory.cgImage(
                width: 2,
                height: 2,
                color: .blue,
            ),
        )
        image.addRepresentation(first)
        image.addRepresentation(second)

        cache.insert(ImageContainer(image: image, animation: .poster), for: request)

        #expect(cache.value(for: request)?.image === image)
    }
    #endif

    private func request(
        pixelTarget: PixelSize? = nil,
        scale: CGFloat = 2,
    ) throws -> ImageRequest {
        try ImageRequest(
            url: URL(string: "https://cdn.example.test/image@2x.png?quality=80")!,
            pixelTarget: pixelTarget,
            displayScale: scale,
        )
    }

    private func standardPlatformAnimation() throws -> PlatformImage {
        #if canImport(UIKit)
        let first = try TestImageFactory.platformImage(width: 1, height: 1)
        let second = try TestImageFactory.platformImage(width: 2, height: 2)
        return try #require(
            UIImage.animatedImage(
                with: [first, second],
                duration: 0.2,
            ),
        )
        #elseif canImport(AppKit)
        return try #require(
            NSImage(data: TestImageFactory.animatedGIF()),
        )
        #endif
    }
}
