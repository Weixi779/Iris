//
//  ImageDataStoring.swift
//  IrisCache
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

/// Asynchronous storage for encoded image data.
///
/// A conforming store owns admission, eviction, expiration, capacity, I/O,
/// observation, and synchronization. `nil` means a cache miss. Every awaited
/// call has a real completion point; an implementation must not hide an
/// unobserved detached write behind an early successful return.
public protocol ImageDataStoring<Key>: Sendable {
    associatedtype Key: Hashable & Sendable

    func value(for key: Key) async throws -> Data?
    func insert(_ data: Data, for key: Key) async throws
    func removeValue(for key: Key) async throws

    /// Removes every value owned by this configured store.
    ///
    /// A store wrapper that owns a namespace may scope this operation itself.
    func removeAll() async throws
}
