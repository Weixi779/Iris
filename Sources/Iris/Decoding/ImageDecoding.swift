//
//  ImageDecoding.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics
import Foundation

/// A format-specific partial decoder in a Pipeline's ordered decoder chain.
///
/// Returning `nil` means the decoder does not support the input and allows the
/// next decoder to run. Once a decoder recognizes the format, failures must be
/// thrown so corrupt or rejected data cannot silently fall through.
///
/// `pixelTarget` is the maximum pixel-size boundary for decoded output rather
/// than an exact output size. Output may be smaller but must not exceed either
/// dimension. `displayScale` must be applied to the returned platform image and
/// every lazily decoded animation frame even when `pixelTarget` is `nil`.
///
/// A Pipeline retains and may call the same decoder concurrently for its
/// lifetime. Conforming types must therefore keep output-affecting
/// configuration stable and satisfy their `Sendable` contract.
public protocol ImageDecoding: Sendable {
    func decode(
        _ data: Data,
        pixelTarget: PixelSize?,
        displayScale: CGFloat,
    ) async throws -> ImageContainer?
}

public enum ImageDecodingError: Error, Equatable, Sendable {
    case unsupportedFormat
    case invalidDisplayScale
    case corruptedData
    case invalidImageMetadata
    case resourceLimitExceeded(maximumPixelCount: UInt64, requestedPixelCount: UInt64)
    case animationFrameLimitExceeded(maximumFrameCount: Int, requestedFrameCount: Int)
    case unexpectedOutputDimensions
    case platformImageCreationFailed
    case animatedImageSupportUnavailable
}

struct DecodeGeometry: Hashable, Sendable {
    let pixelTarget: PixelSize?
    let displayScale: CGFloat

    init(pixelTarget: PixelSize?, displayScale: CGFloat) {
        self.pixelTarget = pixelTarget
        self.displayScale = displayScale
    }

    init(_ request: ImageRequest) {
        self.init(pixelTarget: request.pixelTarget, displayScale: request.displayScale)
    }
}
