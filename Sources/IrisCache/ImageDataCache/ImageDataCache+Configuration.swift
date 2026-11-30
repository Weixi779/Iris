//
//  ImageDataCache+Configuration.swift
//  IrisCache
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import Iris

public extension ImageDataCache {
    /// Creates a cache in the backing store's encoded-resource compatibility domain.
    ///
    /// When provider scopes can return different bytes for the same input,
    /// `keyProvider` must add a stable scope namespace or use a distinct store.
    convenience init<Key, KeyProvider, Store>(
        keyProvider: KeyProvider,
        store: Store,
    ) where
        Key: Hashable & Sendable,
        KeyProvider: CacheKeyProviding<URL, Key>,
        Store: ImageDataStoring<Key>
    {
        self.init(
            endpoint: ConfiguredImageDataCacheEndpoint(
                keyProvider: keyProvider,
                store: store,
            ),
        )
    }

    /// Creates a cache keyed by the complete URL string.
    ///
    /// Use this convenience only when the URL fully identifies the encoded
    /// resource within a dedicated or otherwise compatible provider keyspace.
    convenience init<Store>(
        store: Store,
    ) where Store: ImageDataStoring<String> {
        self.init(keyProvider: URLCacheKeyProvider(), store: store)
    }
}

private final class ConfiguredImageDataCacheEndpoint<
    Key: Hashable & Sendable,
    KeyProvider: CacheKeyProviding<URL, Key>,
    Store: ImageDataStoring<Key>,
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
            removeValue: { [self] in try await store.removeValue(for: key) },
        )
    }

    func removeAll() async throws {
        try await store.removeAll()
    }
}
