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
    /// Creates the default image store for one Pipeline's memory budget.
    convenience init(memory: ImageMemoryBudget) throws(ImageMemoryBudget.AttachmentError) {
        let store = DefaultImageMemoryStore(byteLimit: memory.configuration.imageCacheByteLimit, memory: memory)
        let endpoint = ConfiguredImageCacheEndpoint(
            keyProvider: URLCacheKeyProvider(),
            store: store,
            memory: memory,
            insert: store.insert(_:for:generation:),
        )
        try memory.attachImageCache(endpoint)
        self.init(endpoint: endpoint, supportsImmediateRead: true, memoryBudget: memory)
    }

    /// Creates a custom image store for one Pipeline's memory budget.
    /// The store must enforce the supplied byte limit and own a dedicated keyspace.
    /// Route writes through this cache. Store writes and clears are synchronous
    /// and must not reenter this cache's mutation methods or wait on the main actor.
    convenience init<ResourceKey, KeyProvider, Store>(
        memory: ImageMemoryBudget,
        keyProvider: KeyProvider,
        makeStore: (Int) throws -> Store,
    ) throws where
        ResourceKey: Hashable & Sendable,
        KeyProvider: CacheKeyProviding<URL, ResourceKey>,
        Store: ImageStoring<ImageCacheKey<ResourceKey>>
    {
        let store = try makeStore(memory.configuration.imageCacheByteLimit)
        let writeLock = NSLock()
        let endpoint = ConfiguredImageCacheEndpoint(
            keyProvider: keyProvider,
            store: store,
            memory: memory,
            insert: { container, key, generation in
                writeLock.withLock {
                    guard memory.allowsWrite(generation) else { return }
                    store.insert(container, for: key)
                }
            },
            removeAll: { writeLock.withLock { store.removeAll() } },
        )
        try memory.attachImageCache(endpoint)
        self.init(endpoint: endpoint, memoryBudget: memory)
    }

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
>: ImageCacheEndpoint, ImageMemoryCacheParticipant {
    private let keyProvider: KeyProvider
    private let store: Store
    private let memory: ImageMemoryBudget?
    private let insert: @Sendable (ImageContainer, ImageCacheKey<ResourceKey>, UInt64?) -> Void
    private let clear: @Sendable () -> Void
    private let scope = CacheEndpointScope()

    init(
        keyProvider: KeyProvider,
        store: Store,
        memory: ImageMemoryBudget? = nil,
        insert: (@Sendable (ImageContainer, ImageCacheKey<ResourceKey>, UInt64?) -> Void)? = nil,
        removeAll: (@Sendable () -> Void)? = nil,
    ) {
        self.keyProvider = keyProvider
        self.store = store
        self.memory = memory
        self.insert = insert ?? { container, key, _ in store.insert(container, for: key) }
        clear = removeAll ?? store.removeAll
    }

    func access(for request: ImageRequest) -> ImageCacheAccess {
        let generation = memory?.writeGeneration
        let key = ImageCacheKey(
            resourceKey: keyProvider.key(for: request.url),
            pixelTarget: request.pixelTarget,
            displayScale: request.displayScale,
            processorIdentifiers: request.processorIdentifiers,
        )

        return ImageCacheAccess(
            identity: ImageCacheAccessIdentity(endpoint: scope, key: key),
            value: { [self] in store.value(for: key) },
            insert: { [self] container in insert(container, key, generation) },
            removeValue: { [self] in store.removeValue(for: key) },
        )
    }

    func removeAll() {
        clear()
    }

    @MainActor
    func removeAllCachedImages() {
        removeAll()
    }
}
