//
//  ImageDataCache.swift
//  Iris
//
//  Created by weixi on 2026/8/9.
//

import Foundation

/// A configured encoded-data cache which binds encoded-resource identity to storage.
///
/// This endpoint and its backing logical keyspace form one encoded-resource
/// compatibility domain. Sharing them across providers declares that equal
/// cache keys identify interchangeable encoded bytes. Separate
/// `ImageDataCache` instances do not isolate equal physical keys in a shared
/// store.
public final class ImageDataCache: Sendable {
    private let endpoint: any ImageDataCacheEndpoint

    /// Creates a cache in the backing store's encoded-resource compatibility domain.
    ///
    /// When provider scopes can return different bytes for the same input,
    /// `keyProvider` must add a stable scope namespace or use a distinct store.
    public init<Key, KeyProvider, Store>(
        keyProvider: KeyProvider,
        store: Store
    ) where
        Key: Hashable & Sendable,
        KeyProvider: CacheKeyProviding<URL, Key>,
        Store: ImageDataStoring<Key>
    {
        endpoint = ConfiguredImageDataCacheEndpoint(
            keyProvider: keyProvider,
            store: store
        )
    }

    /// Creates a cache keyed by the complete URL string.
    ///
    /// Use this convenience only when the URL fully identifies the encoded
    /// resource within a dedicated or otherwise compatible provider keyspace.
    public convenience init<Store>(
        store: Store
    ) where Store: ImageDataStoring<String> {
        self.init(keyProvider: URLCacheKeyProvider(), store: store)
    }

    public func value(for url: URL) async throws -> Data? {
        try await access(for: url).value()
    }

    public func insert(_ data: Data, for url: URL) async throws {
        try await access(for: url).insert(data)
    }

    public func removeValue(for url: URL) async throws {
        try await access(for: url).removeValue()
    }

    /// Removes every value owned by the configured backing store.
    ///
    /// Key-provider namespaces do not narrow this operation. Other endpoints
    /// sharing that store are cleared too unless the store itself is scoped.
    public func removeAll() async throws {
        try await endpoint.removeAll()
    }

    func access(for url: URL) -> ImageDataCacheAccess {
        endpoint.access(for: url)
    }
}

private protocol ImageDataCacheEndpoint: Sendable {
    func access(for url: URL) -> ImageDataCacheAccess
    func removeAll() async throws
}

private final class ConfiguredImageDataCacheEndpoint<
    Key: Hashable & Sendable,
    KeyProvider: CacheKeyProviding<URL, Key>,
    Store: ImageDataStoring<Key>
>: ImageDataCacheEndpoint, Sendable {
    private let keyProvider: KeyProvider
    private let store: Store
    private let scope = CacheEndpointScope()

    init(keyProvider: KeyProvider, store: Store) {
        self.keyProvider = keyProvider
        self.store = store
    }

    func access(for url: URL) -> ImageDataCacheAccess {
        let key = keyProvider.key(for: url)

        return ImageDataCacheAccess(
            identity: ImageDataCacheAccessIdentity(endpoint: scope, key: key),
            value: { [self] in try await store.value(for: key) },
            insert: { [self] data in try await store.insert(data, for: key) },
            removeValue: { [self] in try await store.removeValue(for: key) }
        )
    }

    func removeAll() async throws {
        try await store.removeAll()
    }
}
