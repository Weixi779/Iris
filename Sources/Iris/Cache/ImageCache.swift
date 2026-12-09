//
//  ImageCache.swift
//  Iris
//
//  Created by weixi on 2026/8/9.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

/// A configured final-image cache which binds resource identity to storage.
///
/// Animated results retain their source in the container. The immediately
/// displayable image must be static. A standard platform animation in that
/// field is rejected on insert and treated as a miss on read.
///
/// This facade and its backing logical keyspace form one final-result
/// compatibility domain. Equal keys must identify interchangeable final images
/// across decoder, processing, client, account, and resource scopes. Separate
/// `ImageCache` instances do not isolate equal physical keys in a shared store.
/// The Pipeline may query this cache before its network client prepares
/// authentication or request headers.
/// Import `IrisCache` to construct the default key-provider/store-backed facade.
public final class ImageCache: Sendable {
    private let endpoint: any ImageCacheEndpoint
    package let supportsImmediateRead: Bool
    let memoryBudget: ImageMemoryBudget?

    package init(
        endpoint: any ImageCacheEndpoint,
        supportsImmediateRead: Bool = false,
        memoryBudget: ImageMemoryBudget? = nil,
    ) {
        self.endpoint = endpoint
        self.supportsImmediateRead = supportsImmediateRead
        self.memoryBudget = memoryBudget
    }

    public func value(for request: ImageRequest) -> ImageContainer? {
        access(for: request).value()
    }

    /// Offers a complete final image result to the cache.
    ///
    /// The backing store determines admission and how long the result remains resident.
    public func insert(_ container: ImageContainer, for request: ImageRequest) {
        access(for: request).insert(container)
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
