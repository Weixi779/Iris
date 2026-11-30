//
//  ImageDataCache.swift
//  Iris
//
//  Created by weixi on 2026/8/9.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

/// A configured encoded-data cache which binds encoded-resource identity to storage.
///
/// This facade and its backing logical keyspace form one encoded-resource
/// compatibility domain. Sharing them across providers declares that equal
/// cache keys identify interchangeable encoded bytes. Separate
/// `ImageDataCache` instances do not isolate equal physical keys in a shared
/// store.
/// Import `IrisCache` to construct the default key-provider/store-backed facade.
public final class ImageDataCache: Sendable {
    private let endpoint: any ImageDataCacheEndpoint

    package init(endpoint: any ImageDataCacheEndpoint) {
        self.endpoint = endpoint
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

    package func access(for url: URL) -> ImageDataCacheAccess {
        endpoint.access(for: url)
    }
}

package protocol ImageDataCacheEndpoint: Sendable {
    func access(for url: URL) -> ImageDataCacheAccess
    func removeAll() async throws
}
