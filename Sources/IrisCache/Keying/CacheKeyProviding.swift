//
//  CacheKeyProviding.swift
//  IrisCache
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

/// Maps a domain input to the key understood by a configured cache store.
///
/// Implementations must be synchronous, non-blocking, and deterministic for
/// the lifetime of the configured cache which owns them. A memory-only cache
/// requires no stability beyond that lifetime. When paired with a persistent
/// store, equal domain inputs must produce resource-key values that remain
/// stable across process launches.
///
/// The store remains responsible for encoding the complete key into a stable
/// physical location. A persistent store must not use `Hashable.hashValue` as
/// that encoding.
public protocol CacheKeyProviding<Input, Key>: Sendable {
    associatedtype Input: Sendable
    associatedtype Key: Hashable & Sendable

    func key(for input: Input) -> Key
}
