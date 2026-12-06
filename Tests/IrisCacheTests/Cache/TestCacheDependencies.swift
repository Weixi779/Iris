//
//  TestCacheDependencies.swift
//  IrisCacheTests
//
//  Created by weixi on 2026/8/9.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
@testable import Iris
import IrisCache

final class TestImageStore<Key: Hashable & Sendable>:
    ImageStoring,
    @unchecked Sendable
{
    private let lock = NSLock()
    private var values: [Key: ImageContainer] = [:]

    var keys: [Key] {
        lock.lock()
        defer { lock.unlock() }
        return Array(values.keys)
    }

    func value(for key: Key) -> ImageContainer? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    func insert(_ container: ImageContainer, for key: Key) {
        lock.lock()
        defer { lock.unlock() }
        values[key] = container
    }

    func removeValue(for key: Key) {
        lock.lock()
        defer { lock.unlock() }
        values[key] = nil
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        values.removeAll()
    }
}

actor TestImageDataStore<Key: Hashable & Sendable>: ImageDataStoring {
    private var values: [Key: Data] = [:]

    func value(for key: Key) async throws -> Data? {
        values[key]
    }

    func insert(_ data: Data, for key: Key) async throws {
        values[key] = data
    }

    func removeValue(for key: Key) async throws {
        values[key] = nil
    }

    func removeAll() async throws {
        values.removeAll()
    }

    func keys() -> [Key] {
        Array(values.keys)
    }
}

final class CountingURLCacheKeyProvider<Key: Hashable & Sendable>:
    CacheKeyProviding,
    @unchecked Sendable
{
    private let lock = NSLock()
    private let operation: @Sendable (URL) -> Key
    private var _callCount = 0

    init(operation: @escaping @Sendable (URL) -> Key) {
        self.operation = operation
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _callCount
    }

    func key(for input: URL) -> Key {
        lock.lock()
        _callCount += 1
        lock.unlock()
        return operation(input)
    }
}

struct TestNamespacedURLCacheKey: Hashable, Sendable {
    let namespace: String
    let url: String
}

struct TestNamespacedURLCacheKeyProvider: CacheKeyProviding {
    let namespace: String

    func key(for input: URL) -> TestNamespacedURLCacheKey {
        TestNamespacedURLCacheKey(
            namespace: namespace,
            url: input.absoluteString,
        )
    }
}
