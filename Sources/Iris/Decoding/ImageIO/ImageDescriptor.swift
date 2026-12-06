//
//  ImageDescriptor.swift
//  Iris
//
//  Created by weixi on 2026/8/5.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import ImageIO

struct ImageDescriptor: Sendable {
    let frameCount: Int
    let pixelSize: PixelSize
    let orientation: UInt32

    var orientedPixelSize: PixelSize {
        guard (5 ... 8).contains(orientation) else { return pixelSize }
        return PixelSize(validWidth: pixelSize.height, height: pixelSize.width)
    }

    init(
        frameCount: Int,
        pixelSize: PixelSize,
        orientation: UInt32,
    ) throws {
        guard frameCount > 0,
              pixelSize.width > 0,
              pixelSize.height > 0,
              (1 ... 8).contains(orientation)
        else {
            throw ImageDecodingError.invalidImageMetadata
        }

        self.frameCount = frameCount
        self.pixelSize = pixelSize
        self.orientation = orientation
    }

    init(
        source: CGImageSource,
        frameCount: Int,
    ) throws {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(
            source,
            0,
            nil,
        ) as? [CFString: Any],
            let width = Self.positiveInteger(properties[kCGImagePropertyPixelWidth]),
            let height = Self.positiveInteger(properties[kCGImagePropertyPixelHeight])
        else {
            throw ImageDecodingError.invalidImageMetadata
        }

        let orientation = Self.positiveInteger(properties[kCGImagePropertyOrientation]) ?? 1
        guard (1 ... 8).contains(orientation), orientation <= UInt32.max else {
            throw ImageDecodingError.invalidImageMetadata
        }

        try self.init(
            frameCount: frameCount,
            pixelSize: PixelSize(validWidth: width, height: height),
            orientation: UInt32(orientation),
        )
    }

    private static func positiveInteger(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber else { return nil }
        let double = number.doubleValue
        guard double.isFinite,
              double > 0,
              double.rounded(.towardZero) == double,
              double < Double(UInt64.max)
        else {
            return nil
        }
        return UInt64(double)
    }
}

extension PixelSize {
    var estimatedRGBAByteCount: Int? {
        let (pixelCount, pixelCountOverflow) = width.multipliedReportingOverflow(by: height)
        guard !pixelCountOverflow else { return nil }

        let (byteCount, byteCountOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        guard !byteCountOverflow else { return nil }
        return Int(exactly: byteCount)
    }

    var maximumDimension: UInt64 {
        max(width, height)
    }

    func pixelCount() throws -> UInt64 {
        let (result, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow else {
            throw ImageDecodingError.invalidImageMetadata
        }
        return result
    }

    func aspectFit(within target: PixelSize?) -> Self {
        guard let target else { return self }

        let widthRatio = Double(target.width) / Double(width)
        let heightRatio = Double(target.height) / Double(height)
        let ratio = min(1, widthRatio, heightRatio)
        guard ratio < 1 else { return self }

        let fittedWidth = min(
            target.width,
            max(1, UInt64((Double(width) * ratio).rounded(.down))),
        )
        let fittedHeight = min(
            target.height,
            max(1, UInt64((Double(height) * ratio).rounded(.down))),
        )
        return Self(validWidth: fittedWidth, height: fittedHeight)
    }
}
