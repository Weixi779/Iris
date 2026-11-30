//
//  ImageRequest.swift
//  Iris
//
//  Created by weixi on 2026/8/6.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics
import Foundation

/// A stable description of the image result requested by a caller.
///
/// `displayScale` is always explicit because it remains part of the resulting
/// platform image even when no downsampling is requested. Use
/// the URL convenience initializer for original-pixel input represented at `@1x`.
public struct ImageRequest: Hashable, Sendable {
    public let url: URL

    /// The maximum pixel-size boundary for decoded output.
    ///
    /// Decoded output may be smaller but must not exceed either dimension.
    /// `nil` requests the original pixel dimensions.
    public let pixelTarget: PixelSize?

    public let displayScale: CGFloat

    /// Ordered transformations applied after decoding. Equality uses their
    /// stable identifiers; processor operations must honor that identity.
    public let processors: [ImageProcessor]

    public var processorIdentifiers: [String] { processors.map(\.identifier) }

    /// Creates an original-pixel request represented at `@1x`.
    ///
    /// This initializer does not infer a screen or presentation environment.
    public init(url: URL, processors: [ImageProcessor] = []) {
        self.url = url
        pixelTarget = nil
        displayScale = 1
        self.processors = processors
    }

    public init(
        url: URL,
        pixelTarget: PixelSize? = nil,
        displayScale: CGFloat,
        processors: [ImageProcessor] = [],
    ) throws(ImageRequestError) {
        guard displayScale.isFinite, displayScale > 0 else {
            throw .invalidDisplayScale
        }
        self.url = url
        self.pixelTarget = pixelTarget
        self.displayScale = displayScale
        self.processors = processors
    }
}

public enum ImageRequestError: Error, Equatable, Sendable {
    case invalidDisplayScale
}
