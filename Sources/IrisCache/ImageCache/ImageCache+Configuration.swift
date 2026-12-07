//
//  ImageCache+Configuration.swift
//  IrisCache
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import Iris

public extension ImageCache {
    /// Creates a cache in the backing store's final-result compatibility domain.
    ///
    /// When incompatible result or client scopes share a store, `keyProvider`
    /// must add a stable scope namespace or those scopes must use distinct
    /// physical stores or keyspaces.
    convenience init<ResourceKey, KeyProvider, Store>(
        keyProvider: KeyProvider,
        store: Store,
    ) where
        ResourceKey: Hashable & Sendable,
        KeyProvider: CacheKeyProviding<URL, ResourceKey>,
        Store: ImageStoring<ImageCacheKey<ResourceKey>>
    {
        self.init(
            endpoint: ConfiguredImageCacheEndpoint(
                keyProvider: keyProvider,
                store: store,
            ),
        )
    }

    /// Creates a cache keyed by the complete URL string.
    ///
    /// The URL-only resource key adds no decoder, client, or account scope.
    /// Use this convenience only with a dedicated keyspace, or one in which the
    /// same URL, pixel target, display scale and processor identifiers identify interchangeable
    /// final images.
    convenience init<Store>(
        store: Store,
    ) where Store: ImageStoring<ImageCacheKey<String>> {
        self.init(keyProvider: URLCacheKeyProvider(), store: store)
    }
}

extension ImageCache {
    convenience init(defaultMemoryByteLimit: Int) {
        self.init(
            endpoint: ConfiguredImageCacheEndpoint(
                keyProvider: URLCacheKeyProvider(),
                store: DefaultImageMemoryStore(byteLimit: defaultMemoryByteLimit),
            ),
            supportsImmediateRead: true,
        )
    }
}

private final class ConfiguredImageCacheEndpoint<
    ResourceKey: Hashable & Sendable,
    KeyProvider: CacheKeyProviding<URL, ResourceKey>,
    Store: ImageStoring<ImageCacheKey<ResourceKey>>,
>: ImageCacheEndpoint, Sendable {
    private let keyProvider: KeyProvider
    private let store: Store
    private let scope = CacheEndpointScope()

    init(keyProvider: KeyProvider, store: Store) {
        self.keyProvider = keyProvider
        self.store = store
    }

    func access(for request: ImageRequest) -> ImageCacheAccess {
        let key = ImageCacheKey(
            resourceKey: keyProvider.key(for: request.url),
            pixelTarget: request.pixelTarget,
            displayScale: request.displayScale,
            processorIdentifiers: request.processorIdentifiers,
        )

        return ImageCacheAccess(
            identity: ImageCacheAccessIdentity(endpoint: scope, key: key),
            value: { [self] in store.value(for: key) },
            insert: { [self] container in store.insert(container, for: key) },
            removeValue: { [self] in store.removeValue(for: key) },
        )
    }

    func removeAll() {
        store.removeAll()
    }
}
