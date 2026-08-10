//
//  ImageCache.swift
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

/// A configured static final-image cache which binds resource identity to storage.
///
/// Standard platform animation representations are not admitted. An animated
/// value already present in the backing store is treated as a cache miss.
///
/// This endpoint and its backing logical keyspace form one final-result
/// compatibility domain. Equal keys must identify interchangeable final images
/// across decoder, processing, provider, account, and resource scopes. Separate
/// `ImageCache` instances do not isolate equal physical keys in a shared store.
/// The Pipeline may query this cache before its network provider prepares
/// authentication or request headers.
public final class ImageCache: Sendable {
    private let endpoint: any ImageCacheEndpoint

    /// Creates a cache in the backing store's final-result compatibility domain.
    ///
    /// When incompatible result or provider scopes share a store, `keyProvider`
    /// must add a stable scope namespace or those scopes must use distinct
    /// physical stores or keyspaces.
    public init<ResourceKey, KeyProvider, Store>(
        keyProvider: KeyProvider,
        store: Store
    ) where
        ResourceKey: Hashable & Sendable,
        KeyProvider: CacheKeyProviding<URL, ResourceKey>,
        Store: ImageStoring<ImageCacheKey<ResourceKey>>
    {
        endpoint = ConfiguredImageCacheEndpoint(
            keyProvider: keyProvider,
            store: store
        )
    }

    /// Creates a cache keyed by the complete URL string.
    ///
    /// The URL-only resource key adds no decoder, provider, or account scope.
    /// Use this convenience only with a dedicated keyspace, or one in which the
    /// same URL and output geometry always identify interchangeable final images.
    public convenience init<Store>(
        store: Store
    ) where Store: ImageStoring<ImageCacheKey<String>> {
        self.init(keyProvider: URLCacheKeyProvider(), store: store)
    }

    public func value(for request: ImageRequest) -> PlatformImage? {
        access(for: request).value()
    }

    /// Offers a static final image to the cache.
    ///
    /// Standard platform animation representations are silently rejected.
    public func insert(_ image: PlatformImage, for request: ImageRequest) {
        access(for: request).insert(image)
    }

    public func removeValue(for request: ImageRequest) {
        access(for: request).removeValue()
    }

    /// Removes every value owned by the configured backing store.
    ///
    /// Resource-key namespaces do not narrow this operation. Other endpoints
    /// sharing that store are cleared too unless the store itself is scoped.
    public func removeAll() {
        endpoint.removeAll()
    }

    func access(for request: ImageRequest) -> ImageCacheAccess {
        endpoint.access(for: request)
    }
}

private protocol ImageCacheEndpoint: Sendable {
    func access(for request: ImageRequest) -> ImageCacheAccess
    func removeAll()
}

private final class ConfiguredImageCacheEndpoint<
    ResourceKey: Hashable & Sendable,
    KeyProvider: CacheKeyProviding<URL, ResourceKey>,
    Store: ImageStoring<ImageCacheKey<ResourceKey>>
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
            outputGeometry: request.outputGeometry
        )

        return ImageCacheAccess(
            identity: ImageCacheAccessIdentity(endpoint: scope, key: key),
            value: { [self] in
                guard let image = store.value(for: key),
                      !image.isStandardPlatformAnimation
                else {
                    return nil
                }
                return image
            },
            insert: { [self] image in
                guard !image.isStandardPlatformAnimation else { return }
                store.insert(image, for: key)
            },
            removeValue: { [self] in store.removeValue(for: key) }
        )
    }

    func removeAll() {
        store.removeAll()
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
