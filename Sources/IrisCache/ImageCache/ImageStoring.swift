//
//  ImageStoring.swift
//  IrisCache
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import Iris

/// Synchronous storage for final image containers.
///
/// A conforming store owns admission, eviction, expiration, capacity,
/// observation, and synchronization. `nil` means a cache miss. Returning from
/// `insert` does not guarantee that the candidate was admitted or remains
/// resident.
///
/// The container's immediately displayable image must be static, including for
/// opaque third-party image subclasses. Playback capability belongs to its
/// animation source. Shared platform images must be treated as read-only.
public protocol ImageStoring<Key>: Sendable {
    associatedtype Key: Hashable & Sendable

    func value(for key: Key) -> ImageContainer?
    func insert(_ container: ImageContainer, for key: Key)
    func removeValue(for key: Key)

    /// Removes every value owned by this configured store.
    ///
    /// A store wrapper that owns a namespace may scope this operation itself.
    func removeAll()
}
