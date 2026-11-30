//
//  URLCacheKeyProvider.swift
//  IrisCache
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

/// Uses the complete URL string, including its path and query, as a cache key.
public struct URLCacheKeyProvider: CacheKeyProviding {
    public init() {}

    public func key(for input: URL) -> String {
        input.absoluteString
    }
}
