//
//  CacheAccess.swift
//  Iris
//
//  Created by weixi on 2026/8/9.
//

import Foundation

final class CacheEndpointScope: Hashable, Sendable {
    static func == (lhs: CacheEndpointScope, rhs: CacheEndpointScope) -> Bool {
        lhs === rhs
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

private struct CacheAccessIdentity: Hashable, Sendable {
    private let endpoint: CacheEndpointScope
    private let key: any CacheAccessKeyBox

    init<Key: Hashable & Sendable>(
        endpoint: CacheEndpointScope,
        key: Key
    ) {
        self.endpoint = endpoint
        self.key = ConcreteCacheAccessKeyBox(key)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.endpoint == rhs.endpoint && lhs.key.isEqual(to: rhs.key)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(endpoint)
        key.hash(into: &hasher)
    }
}

private protocol CacheAccessKeyBox: Sendable {
    func isEqual(to other: any CacheAccessKeyBox) -> Bool
    func hash(into hasher: inout Hasher)
}

private struct ConcreteCacheAccessKeyBox<Key: Hashable & Sendable>: CacheAccessKeyBox {
    let key: Key

    init(_ key: Key) {
        self.key = key
    }

    func isEqual(to other: any CacheAccessKeyBox) -> Bool {
        guard let other = other as? Self else { return false }
        return key == other.key
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(Key.self))
        hasher.combine(key)
    }
}

struct ImageCacheAccessIdentity: Hashable, Sendable {
    private let value: CacheAccessIdentity

    init<Key: Hashable & Sendable>(
        endpoint: CacheEndpointScope,
        key: Key
    ) {
        value = CacheAccessIdentity(endpoint: endpoint, key: key)
    }
}

struct ImageDataCacheAccessIdentity: Hashable, Sendable {
    private let value: CacheAccessIdentity

    init<Key: Hashable & Sendable>(
        endpoint: CacheEndpointScope,
        key: Key
    ) {
        value = CacheAccessIdentity(endpoint: endpoint, key: key)
    }
}

struct ImageCacheAccess: Sendable {
    let identity: ImageCacheAccessIdentity

    private let valueOperation: @Sendable () -> PlatformImage?
    private let insertOperation: @Sendable (PlatformImage) -> Void
    private let removeValueOperation: @Sendable () -> Void

    init(
        identity: ImageCacheAccessIdentity,
        value: @escaping @Sendable () -> PlatformImage?,
        insert: @escaping @Sendable (PlatformImage) -> Void,
        removeValue: @escaping @Sendable () -> Void
    ) {
        self.identity = identity
        valueOperation = value
        insertOperation = insert
        removeValueOperation = removeValue
    }

    func value() -> PlatformImage? {
        valueOperation()
    }

    func insert(_ image: PlatformImage) {
        insertOperation(image)
    }

    func removeValue() {
        removeValueOperation()
    }
}

struct ImageDataCacheAccess: Sendable {
    let identity: ImageDataCacheAccessIdentity

    private let valueOperation: @Sendable () async throws -> Data?
    private let insertOperation: @Sendable (Data) async throws -> Void
    private let removeValueOperation: @Sendable () async throws -> Void

    init(
        identity: ImageDataCacheAccessIdentity,
        value: @escaping @Sendable () async throws -> Data?,
        insert: @escaping @Sendable (Data) async throws -> Void,
        removeValue: @escaping @Sendable () async throws -> Void
    ) {
        self.identity = identity
        valueOperation = value
        insertOperation = insert
        removeValueOperation = removeValue
    }

    func value() async throws -> Data? {
        try await valueOperation()
    }

    func insert(_ data: Data) async throws {
        try await insertOperation(data)
    }

    func removeValue() async throws {
        try await removeValueOperation()
    }
}
