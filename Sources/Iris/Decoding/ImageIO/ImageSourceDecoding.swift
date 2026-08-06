//
//  ImageSourceDecoding.swift
//  Iris
//
//  Created by weixi on 2026/8/5.
//

import CoreGraphics
import Foundation
import ImageIO

extension CGImageSource {
    func decodedImage(
        at index: Int,
        descriptor: ImageDescriptor,
        size: ImageDecodingSize?,
        configuration: ImageDecoderConfiguration
    ) throws -> CGImage {
        let orientedPixelSize = descriptor.orientedPixelSize
        let outputPixelSize = orientedPixelSize.aspectFit(within: size)
        try admitDecodedImageSize(
            outputPixelSize,
            configuration: configuration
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
                options as CFDictionary
            ) else {
                throw ImageDecodingError.corruptedData
            }
            image = decoded
        } else {
            guard let decoded = CGImageSourceCreateImageAtIndex(
                self,
                index,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            ) else {
                throw ImageDecodingError.corruptedData
            }
            image = decoded
        }

        try validateDecodedImageSize(
            PixelSize(
                validWidth: UInt64(image.width),
                height: UInt64(image.height)
            ),
            maximumDimension: outputPixelSize.maximumDimension,
            size: size,
            configuration: configuration
        )
        return image
    }
}

func validateDecodedImageSize(
    _ actual: PixelSize,
    maximumDimension: UInt64,
    size: ImageDecodingSize?,
    configuration: ImageDecoderConfiguration
) throws {
    try admitDecodedImageSize(
        actual,
        configuration: configuration
    )
    guard actual.width <= maximumDimension,
          actual.height <= maximumDimension
    else {
        throw ImageDecodingError.unexpectedOutputDimensions
    }

    if let size {
        guard actual.width <= size.maximumPixelWidth,
              actual.height <= size.maximumPixelHeight
        else {
            throw ImageDecodingError.unexpectedOutputDimensions
        }
    }
}

private func admitDecodedImageSize(
    _ size: PixelSize,
    configuration: ImageDecoderConfiguration
) throws {
    let pixelCount = try size.pixelCount()
    guard pixelCount <= configuration.maximumOutputPixelCount else {
        throw ImageDecodingError.resourceLimitExceeded(
            maximumPixelCount: configuration.maximumOutputPixelCount,
            requestedPixelCount: pixelCount
        )
    }
}
