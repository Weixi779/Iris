//
//  ImageDataCacheTests.swift
//  IrisCacheTests
//
//  Created by weixi on 2026/8/9.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
@testable import Iris
import IrisCache
import Testing

@Suite("Image data cache")
struct ImageDataCacheTests {
    @Test("A configured cache can be used independently")
    func directAPI() async throws {
        let store = TestImageDataStore<String>()
        let cache = ImageDataCache(store: store)
        let url = URL(string: "https://cdn.example.test/image.png?quality=80")!
        let data = Data([1, 2, 3])

        #expect(try await cache.value(for: url) == nil)

        try await cache.insert(data, for: url)
        #expect(try await cache.value(for: url) == data)

        try await cache.removeValue(for: url)
        #expect(try await cache.value(for: url) == nil)

        try await cache.insert(data, for: url)
        try await cache.removeAll()
        #expect(try await cache.value(for: url) == nil)
    }

    @Test("One access uses one immutable key snapshot")
    func keySnapshot() async throws {
        let provider = CountingURLCacheKeyProvider { $0.absoluteString }
        let store = TestImageDataStore<String>()
        let cache = ImageDataCache(keyProvider: provider, store: store)
        let url = URL(string: "https://cdn.example.test/image.png?quality=80")!
        let access = cache.access(for: url)
        let data = Data([4, 5, 6])

        #expect(provider.callCount == 1)
        #expect(try await access.value() == nil)
        try await access.insert(data)
        #expect(try await access.value() == data)
        try await access.removeValue()
        #expect(provider.callCount == 1)
    }

    @Test("Direct cache operations preserve backing-store errors")
    func directAPIPreservesFailures() async throws {
        let cache = ImageDataCache(store: FailingImageDataStore())
        let url = URL(string: "https://cdn.example.test/image.png")!

        await #expect(throws: DirectCacheFailure.operation) {
            _ = try await cache.value(for: url)
        }
        await #expect(throws: DirectCacheFailure.operation) {
            try await cache.insert(Data([1]), for: url)
        }
        await #expect(throws: DirectCacheFailure.operation) {
            try await cache.removeValue(for: url)
        }
        await #expect(throws: DirectCacheFailure.operation) {
            try await cache.removeAll()
        }
    }

    @Test("removeAll clears every namespace in the configured Store")
    func removeAllClearsConfiguredStore() async throws {
        let store = TestImageDataStore<TestNamespacedURLCacheKey>()
        let firstCache = ImageDataCache(
            keyProvider: TestNamespacedURLCacheKeyProvider(
                namespace: "first",
            ),
            store: store,
        )
        let secondCache = ImageDataCache(
            keyProvider: TestNamespacedURLCacheKeyProvider(
                namespace: "second",
            ),
            store: store,
        )
        let url = URL(string: "https://cdn.example.test/image.png")!
        let firstData = Data([1, 2, 3])
        let secondData = Data([4, 5, 6])

        try await firstCache.insert(firstData, for: url)
        try await secondCache.insert(secondData, for: url)

        #expect(try await firstCache.value(for: url) == firstData)
        #expect(try await secondCache.value(for: url) == secondData)

        try await firstCache.removeAll()

        #expect(try await firstCache.value(for: url) == nil)
        #expect(try await secondCache.value(for: url) == nil)
        #expect(await store.keys().isEmpty)
    }

    @Test("The default provider preserves the complete URL")
    func completeURLKey() async throws {
        let store = TestImageDataStore<String>()
        let cache = ImageDataCache(store: store)
        let url = URL(string: "https://cdn.example.test/image@200x200.png?quality=80")!

        try await cache.insert(Data([1]), for: url)

        #expect(await store.keys() == [url.absoluteString])
    }
}

private enum DirectCacheFailure: Error {
    case operation
}

private struct FailingImageDataStore: ImageDataStoring {
    func value(for key: String) async throws -> Data? {
        throw DirectCacheFailure.operation
    }

    func insert(_ data: Data, for key: String) async throws {
        throw DirectCacheFailure.operation
    }

    func removeValue(for key: String) async throws {
        throw DirectCacheFailure.operation
    }

    func removeAll() async throws {
        throw DirectCacheFailure.operation
    }
}
