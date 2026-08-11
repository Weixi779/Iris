//
//  ImageRequest.swift
//  Iris
//
//  Created by weixi on 2026/8/6.
//

import CoreGraphics
import Foundation

/// A stable description of the image result requested by a caller.
///
/// `displayScale` is always explicit because it remains part of the resulting
/// platform image even when no downsampling is requested. Use
/// ``init(url:)`` for deterministic original-pixel output represented at `@1x`.
public struct ImageRequest: Sendable {
    public let url: URL

    /// The maximum pixel-size boundary for decoded output.
    ///
    /// Decoded output may be smaller but must not exceed either dimension.
    /// `nil` requests the original pixel dimensions.
    public let pixelTarget: PixelSize?

    public let displayScale: CGFloat

    /// Creates an original-pixel request represented at `@1x`.
    ///
    /// This initializer does not infer a screen or presentation environment.
    public init(url: URL) {
        self.url = url
        pixelTarget = nil
        displayScale = 1
    }

    public init(
        url: URL,
        pixelTarget: PixelSize? = nil,
        displayScale: CGFloat
    ) throws(ImageRequestError) {
        guard displayScale.isFinite, displayScale > 0 else {
            throw .invalidDisplayScale
        }
        self.url = url
        self.pixelTarget = pixelTarget
        self.displayScale = displayScale
    }
}

public enum ImageRequestError: Error, Equatable, Sendable {
    case invalidDisplayScale
}
