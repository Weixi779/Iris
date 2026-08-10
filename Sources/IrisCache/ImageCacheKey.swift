//
//  ImageCacheKey.swift
//  IrisCache
//
//  Created by weixi on 2026/8/10.
//

import CoreGraphics
import Iris

/// The complete key of a final platform image within one compatibility domain.
///
/// Callers customize only `resourceKey`. Iris always appends the validated
/// output geometry so images prepared for different targets or display scales
/// cannot alias in the same store. Decoder, processor, provider, account, and
/// resource scopes are not encoded automatically; `resourceKey` must namespace
/// incompatible results when they share a store.
public struct ImageCacheKey<ResourceKey: Hashable & Sendable>: Hashable, Sendable {
    public let resourceKey: ResourceKey

    public var target: CGSize? {
        outputGeometry.target
    }

    public var displayScale: CGFloat {
        outputGeometry.displayScale
    }

    let outputGeometry: ImageOutputGeometry

    init(
        resourceKey: ResourceKey,
        outputGeometry: ImageOutputGeometry
    ) {
        self.resourceKey = resourceKey
        self.outputGeometry = outputGeometry
    }
}
