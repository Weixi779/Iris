//
//  CacheAccess.swift
//  Iris
//
//  Created by weixi on 2026/8/9.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

package final class CacheEndpointScope: Hashable, Sendable {
    package init() {}

    package static func == (lhs: CacheEndpointScope, rhs: CacheEndpointScope) -> Bool {
        lhs === rhs
    }

    package func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

private struct CacheAccessIdentity: Hashable, Sendable {
    private let endpoint: CacheEndpointScope
    private let key: any CacheAccessKeyBox

    init<Key: Hashable & Sendable>(
        endpoint: CacheEndpointScope,
        key: Key,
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

package struct ImageCacheAccessIdentity: Hashable, Sendable {
    private let value: CacheAccessIdentity

    package init<Key: Hashable & Sendable>(
        endpoint: CacheEndpointScope,
        key: Key,
    ) {
        value = CacheAccessIdentity(endpoint: endpoint, key: key)
    }
}

package struct ImageDataCacheAccessIdentity: Hashable, Sendable {
    private let value: CacheAccessIdentity

    package init<Key: Hashable & Sendable>(
        endpoint: CacheEndpointScope,
        key: Key,
    ) {
        value = CacheAccessIdentity(endpoint: endpoint, key: key)
    }
}

package struct ImageCacheAccess: Sendable {
    package let identity: ImageCacheAccessIdentity

    private let valueOperation: @Sendable () -> ImageContainer?
    private let insertOperation: @Sendable (ImageContainer) -> Void
    private let removeValueOperation: @Sendable () -> Void

    package init(
        identity: ImageCacheAccessIdentity,
        value: @escaping @Sendable () -> ImageContainer?,
        insert: @escaping @Sendable (ImageContainer) -> Void,
        removeValue: @escaping @Sendable () -> Void,
    ) {
        self.identity = identity
        valueOperation = value
        insertOperation = insert
        removeValueOperation = removeValue
    }

    package func value() -> ImageContainer? {
        guard let container = valueOperation(),
              !container.image.isStandardPlatformAnimation
        else {
            return nil
        }
        return container
    }

    package func insert(_ container: ImageContainer) {
        guard !container.image.isStandardPlatformAnimation else { return }
        insertOperation(container)
    }

    package func removeValue() {
        removeValueOperation()
    }
}

package struct ImageDataCacheAccess: Sendable {
    package let identity: ImageDataCacheAccessIdentity

    private let valueOperation: @Sendable () async throws -> Data?
    private let insertOperation: @Sendable (Data) async throws -> Void
    private let removeValueOperation: @Sendable () async throws -> Void

    package init(
        identity: ImageDataCacheAccessIdentity,
        value: @escaping @Sendable () async throws -> Data?,
        insert: @escaping @Sendable (Data) async throws -> Void,
        removeValue: @escaping @Sendable () async throws -> Void,
    ) {
        self.identity = identity
        valueOperation = value
        insertOperation = insert
        removeValueOperation = removeValue
    }

    package func value() async throws -> Data? {
        try await valueOperation()
    }

    package func insert(_ data: Data) async throws {
        try await insertOperation(data)
    }

    package func removeValue() async throws {
        try await removeValueOperation()
    }
}
