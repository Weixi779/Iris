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
/// pixel target and display scale so differently prepared platform images
/// cannot alias in the same store. Decoder, processor, provider, account, and
/// resource scopes are not encoded automatically; `resourceKey` must namespace
/// incompatible results when they share a store.
public struct ImageCacheKey<ResourceKey: Hashable & Sendable>: Hashable, Sendable {
    public let resourceKey: ResourceKey
    public let pixelTarget: PixelSize?
    public let displayScale: CGFloat

    init(
        resourceKey: ResourceKey,
        pixelTarget: PixelSize?,
        displayScale: CGFloat
    ) {
        self.resourceKey = resourceKey
        self.pixelTarget = pixelTarget
        self.displayScale = displayScale
    }
}
