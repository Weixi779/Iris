//
//  ImageCacheKey.swift
//  IrisCache
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics
import Iris

/// The complete key of a final platform image within one compatibility domain.
///
/// Callers customize only `resourceKey`. Iris always appends the validated
/// pixel target, display scale and ordered processor identifiers so differently
/// prepared platform images cannot alias in the same store. Decoder, provider, account, and
/// resource scopes are not encoded automatically; `resourceKey` must namespace
/// incompatible results when they share a store.
public struct ImageCacheKey<ResourceKey: Hashable & Sendable>: Hashable, Sendable {
    public let resourceKey: ResourceKey
    public let pixelTarget: PixelSize?
    public let displayScale: CGFloat
    public let processorIdentifiers: [String]

    init(
        resourceKey: ResourceKey,
        pixelTarget: PixelSize?,
        displayScale: CGFloat,
        processorIdentifiers: [String] = [],
    ) {
        self.resourceKey = resourceKey
        self.pixelTarget = pixelTarget
        self.displayScale = displayScale
        self.processorIdentifiers = processorIdentifiers
    }
}
