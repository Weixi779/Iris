//
//  ImageDecodingSize.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

import CoreGraphics
import Foundation

public struct ImageDecodingSize: Hashable, Sendable {
    public let size: CGSize
    public let scale: CGFloat

    private let pixelWidth: UInt64
    private let pixelHeight: UInt64

    public init(size: CGSize, scale: CGFloat) throws {
        guard size.width.isFinite,
              size.height.isFinite,
              size.width > 0,
              size.height > 0
        else {
            throw ImageDecodingSizeError.invalidSize
        }
        guard scale.isFinite, scale > 0 else {
            throw ImageDecodingSizeError.invalidScale
        }

        guard let pixelWidth = Self.checkedPixelDimension(size.width * scale),
              let pixelHeight = Self.checkedPixelDimension(size.height * scale)
        else {
            throw ImageDecodingSizeError.pixelDimensionsOverflow
        }

        self.size = size
        self.scale = scale
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public enum ImageDecodingSizeError: Error, Equatable, Sendable {
    case invalidSize
    case invalidScale
    case pixelDimensionsOverflow
}

extension ImageDecodingSize {
    var maximumPixelWidth: UInt64 {
        pixelWidth
    }

    var maximumPixelHeight: UInt64 {
        pixelHeight
    }
}

private extension ImageDecodingSize {
    static func checkedPixelDimension(_ value: CGFloat) -> UInt64? {
        guard value.isFinite, value > 0 else { return nil }
        let rounded = value.rounded(.up)
        // CGFloat(UInt64.max) rounds to 2^64 on 64-bit platforms. Strictly
        // staying below that boundary keeps the integer conversion total.
        guard rounded < CGFloat(UInt64.max) else { return nil }
        return UInt64(rounded)
    }
}
