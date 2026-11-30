//
//  ImageCache.swift
//  Iris
//
//  Created by weixi on 2026/8/9.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

/// A configured static final-image cache which binds resource identity to storage.
///
/// Standard platform animation representations are not admitted. An animated
/// value already present in the backing store is treated as a cache miss.
///
/// This facade and its backing logical keyspace form one final-result
/// compatibility domain. Equal keys must identify interchangeable final images
/// across decoder, processing, provider, account, and resource scopes. Separate
/// `ImageCache` instances do not isolate equal physical keys in a shared store.
/// The Pipeline may query this cache before its network provider prepares
/// authentication or request headers.
/// Import `IrisCache` to construct the default key-provider/store-backed facade.
public final class ImageCache: Sendable {
    private let endpoint: any ImageCacheEndpoint

    package init(endpoint: any ImageCacheEndpoint) {
        self.endpoint = endpoint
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

    package func access(for request: ImageRequest) -> ImageCacheAccess {
        endpoint.access(for: request)
    }
}

package protocol ImageCacheEndpoint: Sendable {
    func access(for request: ImageRequest) -> ImageCacheAccess
    func removeAll()
}
