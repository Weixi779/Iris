//
//  CacheAccess.swift
//  Iris
//
//  Created by weixi on 2026/8/9.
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

package struct ImageCacheAccessIdentity: Hashable, Sendable {
    private let value: CacheAccessIdentity

    package init<Key: Hashable & Sendable>(
        endpoint: CacheEndpointScope,
        key: Key
    ) {
        value = CacheAccessIdentity(endpoint: endpoint, key: key)
    }
}

package struct ImageDataCacheAccessIdentity: Hashable, Sendable {
    private let value: CacheAccessIdentity

    package init<Key: Hashable & Sendable>(
        endpoint: CacheEndpointScope,
        key: Key
    ) {
        value = CacheAccessIdentity(endpoint: endpoint, key: key)
    }
}

package struct ImageCacheAccess: Sendable {
    package let identity: ImageCacheAccessIdentity

    private let valueOperation: @Sendable () -> PlatformImage?
    private let insertOperation: @Sendable (PlatformImage) -> Void
    private let removeValueOperation: @Sendable () -> Void

    package init(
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

    package func value() -> PlatformImage? {
        guard let image = valueOperation(),
              !image.isStandardPlatformAnimation
        else {
            return nil
        }
        return image
    }

    package func insert(_ image: PlatformImage) {
        guard !image.isStandardPlatformAnimation else { return }
        insertOperation(image)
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
        removeValue: @escaping @Sendable () async throws -> Void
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

private extension PlatformImage {
    var isStandardPlatformAnimation: Bool {
        #if canImport(UIKit)
        images != nil
        #elseif canImport(AppKit)
        representations.contains { representation in
            guard let bitmap = representation as? NSBitmapImageRep else {
                return false
            }
            let frameCount = bitmap.value(forProperty: .frameCount) as? NSNumber
            return (frameCount?.intValue ?? 1) > 1
        }
        #endif
    }
}
