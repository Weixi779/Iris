//
//  TestImageFactory.swift
//  IrisTestSupport
//
//  Created by weixi on 2026/8/2.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics
import Foundation
import ImageIO
import Iris
import UniformTypeIdentifiers

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

package enum TestImageFactory {
    enum Error: Swift.Error {
        case contextCreationFailed
        case imageCreationFailed
        case destinationCreationFailed
        case destinationFinalizeFailed
        case platformImageHasNoCGImage
        case pixelReadFailed
    }

    package static func encodedImage(
        width: Int,
        height: Int,
        type: UTType = .png,
        orientation: UInt32? = nil,
    ) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            type.identifier as CFString,
            1,
            nil,
        ) else {
            throw Error.destinationCreationFailed
        }
        var properties: [CFString: Any] = [:]
        if let orientation {
            properties[kCGImagePropertyOrientation] = orientation
        }
        CGImageDestinationAddImage(
            destination,
            try cgImage(width: width, height: height, color: .red),
            properties as CFDictionary,
        )
        guard CGImageDestinationFinalize(destination) else {
            throw Error.destinationFinalizeFailed
        }
        return data as Data
    }

    package static func animatedGIF(
        width: Int = 4,
        height: Int = 2,
        durations: [TimeInterval] = [0.05, 0.2],
        rawLoopCount: UInt16? = 0,
    ) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.gif.identifier as CFString,
            durations.count,
            nil,
        ) else {
            throw Error.destinationCreationFailed
        }
        if let rawLoopCount {
            // ImageIO's property counts total finite plays, while the GIF
            // application extension stores repetitions after the first play.
            let imageIOLoopCount = rawLoopCount == 0
                ? 0
                : UInt(rawLoopCount) + 1
            CGImageDestinationSetProperties(
                destination,
                [
                    kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFLoopCount: imageIOLoopCount,
                    ],
                ] as CFDictionary,
            )
        }

        for (index, duration) in durations.enumerated() {
            let color: Color = index.isMultiple(of: 2) ? .red : .blue
            CGImageDestinationAddImage(
                destination,
                try cgImage(width: width, height: height, color: color),
                [
                    kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFUnclampedDelayTime: duration,
                    ],
                ] as CFDictionary,
            )
        }
        guard CGImageDestinationFinalize(destination) else {
            throw Error.destinationFinalizeFailed
        }
        return data as Data
    }

    package static func multiPageTIFF(
        width: Int = 4,
        height: Int = 2,
    ) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.tiff.identifier as CFString,
            2,
            nil,
        ) else {
            throw Error.destinationCreationFailed
        }
        CGImageDestinationAddImage(
            destination,
            try cgImage(width: width, height: height, color: .red),
            nil,
        )
        CGImageDestinationAddImage(
            destination,
            try cgImage(width: width, height: height, color: .blue),
            nil,
        )
        guard CGImageDestinationFinalize(destination) else {
            throw Error.destinationFinalizeFailed
        }
        return data as Data
    }

    package static func platformImage(
        width: Int = 1,
        height: Int = 1,
    ) throws -> PlatformImage {
        let image = try cgImage(width: width, height: height, color: .red)
        #if canImport(UIKit)
        return PlatformImage(cgImage: image, scale: 1, orientation: .up)
        #elseif canImport(AppKit)
        return PlatformImage(
            cgImage: image,
            size: CGSize(width: width, height: height),
        )
        #endif
    }

    package static func pixelSize(of image: PlatformImage) throws -> CGSize {
        let image = try cgImage(of: image)
        return CGSize(width: image.width, height: image.height)
    }

    package static func logicalSize(of image: PlatformImage) -> CGSize {
        image.size
    }

    package static func firstPixel(
        of image: PlatformImage,
    ) throws -> (red: UInt8, blue: UInt8) {
        let image = try cgImage(of: image)
        var bytes = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &bytes,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ) else {
            throw Error.pixelReadFailed
        }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (bytes[0], bytes[2])
    }
}

extension TestImageFactory {
    package enum Color {
        case red
        case blue

        var cgColor: CGColor {
            switch self {
            case .red:
                CGColor(red: 1, green: 0, blue: 0, alpha: 1)
            case .blue:
                CGColor(red: 0, green: 0, blue: 1, alpha: 1)
            }
        }
    }

    package static func cgImage(
        width: Int,
        height: Int,
        color: Color,
    ) throws -> CGImage {
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ) else {
            throw Error.contextCreationFailed
        }
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            throw Error.imageCreationFailed
        }
        return image
    }

    static func cgImage(of image: PlatformImage) throws -> CGImage {
        #if canImport(UIKit)
        guard let image = image.cgImage else {
            throw Error.platformImageHasNoCGImage
        }
        return image
        #elseif canImport(AppKit)
        var rect = CGRect(origin: .zero, size: image.size)
        guard let image = image.cgImage(
            forProposedRect: &rect,
            context: nil,
            hints: nil,
        ) else {
            throw Error.platformImageHasNoCGImage
        }
        return image
        #endif
    }
}
