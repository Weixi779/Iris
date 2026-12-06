//
//  ImageSourceDecoding.swift
//  Iris
//
//  Created by weixi on 2026/8/5.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics
import Foundation
import ImageIO

struct ImageIODecodeInput {
    let data: Data
    let source: CGImageSource
    let frameCount: Int
    let geometry: DecodeGeometry
    let configuration: ImageDecoderConfiguration

    func decodedContainer(
        descriptor: ImageDescriptor,
        animation: ImageAnimation? = nil,
    ) throws -> ImageContainer {
        try Task.checkCancellation()
        let decoded = try source.decodedImage(
            at: 0,
            descriptor: descriptor,
            pixelTarget: geometry.pixelTarget,
            configuration: configuration,
        )
        let image = platformImage(from: decoded, scale: geometry.displayScale)
        try Task.checkCancellation()
        return ImageContainer(image: image, animation: animation)
    }
}

extension CGImageSource {
    static func open(_ data: Data) -> CGImageSource? {
        CGImageSourceCreateWithData(
            data as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary,
        )
    }

    func decodedImage(
        at index: Int,
        descriptor: ImageDescriptor,
        pixelTarget: PixelSize?,
        configuration: ImageDecoderConfiguration,
    ) throws -> CGImage {
        let orientedPixelSize = descriptor.orientedPixelSize
        let outputPixelSize = orientedPixelSize.aspectFit(within: pixelTarget)
        try admitDecodedImageSize(
            outputPixelSize,
            configuration: configuration,
        )

        let needsOrientationTransform = descriptor.orientation != 1
        let needsDownsample = outputPixelSize != orientedPixelSize
        let image: CGImage

        if needsOrientationTransform || needsDownsample {
            guard let maximumPixelSize = Int(exactly: outputPixelSize.maximumDimension) else {
                throw ImageDecodingError.invalidImageMetadata
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
            ]
            guard let decoded = CGImageSourceCreateThumbnailAtIndex(
                self,
                index,
                options as CFDictionary,
            ) else {
                throw ImageDecodingError.corruptedData
            }
            image = decoded
        } else {
            guard let decoded = CGImageSourceCreateImageAtIndex(
                self,
                index,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary,
            ) else {
                throw ImageDecodingError.corruptedData
            }
            image = decoded
        }

        try validateDecodedImageSize(
            PixelSize(
                validWidth: UInt64(image.width),
                height: UInt64(image.height),
            ),
            maximumDimension: outputPixelSize.maximumDimension,
            pixelTarget: pixelTarget,
            configuration: configuration,
        )
        return image
    }
}

func validateDecodedImageSize(
    _ actual: PixelSize,
    maximumDimension: UInt64,
    pixelTarget: PixelSize?,
    configuration: ImageDecoderConfiguration,
) throws {
    try admitDecodedImageSize(
        actual,
        configuration: configuration,
    )
    guard actual.width <= maximumDimension,
          actual.height <= maximumDimension
    else {
        throw ImageDecodingError.unexpectedOutputDimensions
    }

    if let pixelTarget {
        guard actual.width <= pixelTarget.width,
              actual.height <= pixelTarget.height
        else {
            throw ImageDecodingError.unexpectedOutputDimensions
        }
    }
}

private func admitDecodedImageSize(
    _ size: PixelSize,
    configuration: ImageDecoderConfiguration,
) throws {
    let pixelCount = try size.pixelCount()
    guard pixelCount <= configuration.maximumOutputPixelCount else {
        throw ImageDecodingError.resourceLimitExceeded(
            maximumPixelCount: configuration.maximumOutputPixelCount,
            requestedPixelCount: pixelCount,
        )
    }
}
