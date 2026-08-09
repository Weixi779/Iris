//
//  ImageDecoding.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

import CoreGraphics
import Foundation

/// A format-specific partial decoder in a Pipeline's ordered decoder chain.
///
/// Returning `nil` means the decoder does not support the input and allows the
/// next decoder to run. Once a decoder recognizes the format, failures must be
/// thrown so corrupt or rejected data cannot silently fall through.
///
/// `target` is an optional maximum logical-size boundary in points, not an
/// exact output size or a pixel size. `displayScale` must be applied to the
/// returned platform image and every lazily decoded animation frame even when
/// `target` is `nil`.
///
/// A Pipeline retains and may call the same decoder concurrently for its
/// lifetime. Conforming types must therefore keep output-affecting
/// configuration stable and satisfy their `Sendable` contract.
public protocol ImageDecoding: Sendable {
    func decode(
        _ data: Data,
        target: CGSize?,
        displayScale: CGFloat
    ) async throws -> ImageContainer?
}

public enum ImageDecodingError: Error, Equatable, Sendable {
    case unsupportedFormat
    case invalidTargetSize
    case invalidDisplayScale
    case targetPixelDimensionsOverflow
    case corruptedData
    case invalidImageMetadata
    case resourceLimitExceeded(maximumPixelCount: UInt64, requestedPixelCount: UInt64)
    case unexpectedOutputDimensions
    case platformImageCreationFailed
    case animatedImageSupportUnavailable
}
