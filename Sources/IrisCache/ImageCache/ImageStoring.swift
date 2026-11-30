//
//  ImageStoring.swift
//  IrisCache
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import Iris

/// Synchronous storage for static final platform images.
///
/// A conforming store owns admission, eviction, expiration, capacity,
/// observation, and synchronization. `nil` means a cache miss. Returning from
/// `insert` does not guarantee that the candidate was admitted or remains
/// resident.
///
/// Conformers must store and return only images known to be static. `ImageCache`
/// rejects standard `UIImage` and `NSBitmapImageRep` animation representations,
/// but cannot inspect animation hidden by an opaque third-party image subclass.
/// Supplying such a dynamic value violates this protocol's contract.
public protocol ImageStoring<Key>: Sendable {
    associatedtype Key: Hashable & Sendable

    func value(for key: Key) -> PlatformImage?
    func insert(_ image: PlatformImage, for key: Key)
    func removeValue(for key: Key)

    /// Removes every value owned by this configured store.
    ///
    /// A store wrapper that owns a namespace may scope this operation itself.
    func removeAll()
}
