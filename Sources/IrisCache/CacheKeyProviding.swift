//
//  CacheKeyProviding.swift
//  IrisCache
//
//  Created by weixi on 2026/8/10.
//

/// Maps a domain input to the key understood by a configured cache store.
///
/// Implementations must be synchronous, non-blocking, and deterministic for
/// the lifetime of the configured cache which owns them.
public protocol CacheKeyProviding<Input, Key>: Sendable {
    associatedtype Input: Sendable
    associatedtype Key: Hashable & Sendable

    func key(for input: Input) -> Key
}
