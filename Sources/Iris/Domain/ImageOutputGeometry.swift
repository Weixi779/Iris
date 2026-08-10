//
//  ImageOutputGeometry.swift
//  Iris
//
//  Created by weixi on 2026/8/6.
//

import CoreGraphics

/// Validated, process-local output semantics shared by Pipeline identity and
/// decoding implementations.
package struct ImageOutputGeometry: Hashable, Sendable {
    static let originalAt1x = Self(
        validatedTarget: nil,
        displayScale: 1,
        pixelTarget: nil
    )

    package let target: CGSize?
    package let displayScale: CGFloat
    let pixelTarget: ResolvedPixelTarget?

    init(
        target: CGSize?,
        displayScale: CGFloat
    ) throws(ImageOutputGeometryError) {
        guard displayScale.isFinite, displayScale > 0 else {
            throw .invalidDisplayScale
        }

        let pixelTarget: ResolvedPixelTarget?
        if let target {
            guard target.width.isFinite,
                  target.height.isFinite,
                  target.width > 0,
                  target.height > 0
            else {
                throw .invalidTargetSize
            }
            guard let width = Self.pixelDimension(target.width * displayScale),
                  let height = Self.pixelDimension(target.height * displayScale)
            else {
                throw .pixelDimensionsOverflow
            }
            pixelTarget = ResolvedPixelTarget(width: width, height: height)
        } else {
            pixelTarget = nil
        }

        self.target = target
        self.displayScale = displayScale
        self.pixelTarget = pixelTarget
    }

    private init(
        validatedTarget target: CGSize?,
        displayScale: CGFloat,
        pixelTarget: ResolvedPixelTarget?
    ) {
        self.target = target
        self.displayScale = displayScale
        self.pixelTarget = pixelTarget
    }

    private static func pixelDimension(_ value: CGFloat) -> UInt64? {
        guard value.isFinite, value > 0 else { return nil }
        let rounded = value.rounded(.up)
        // CGFloat(UInt64.max) rounds to 2^64 on 64-bit platforms. Staying
        // strictly below that boundary keeps the conversion total.
        guard rounded < CGFloat(UInt64.max) else { return nil }
        return UInt64(rounded)
    }
}

struct ResolvedPixelTarget: Hashable, Sendable {
    let width: UInt64
    let height: UInt64
}

enum ImageOutputGeometryError: Error, Equatable, Sendable {
    case invalidTargetSize
    case invalidDisplayScale
    case pixelDimensionsOverflow
}
