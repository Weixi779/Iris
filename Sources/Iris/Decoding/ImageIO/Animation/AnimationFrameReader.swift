//
//  AnimationFrameReader.swift
//  Iris
//
//  Created by weixi on 2026/8/6.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics
import Foundation
import ImageIO

actor AnimationFrameReader: ImageFrameReader {
    private let data: Data
    private let descriptor: ImageDescriptor
    private let pixelTarget: PixelSize?
    private let displayScale: CGFloat
    private let configuration: ImageDecoderConfiguration

    private var source: CGImageSource?

    init(
        data: Data,
        descriptor: ImageDescriptor,
        pixelTarget: PixelSize?,
        displayScale: CGFloat,
        configuration: ImageDecoderConfiguration,
    ) {
        self.data = data
        self.descriptor = descriptor
        self.pixelTarget = pixelTarget
        self.displayScale = displayScale
        self.configuration = configuration
    }

    func frame(at index: Int) async throws -> PlatformImage {
        try Task.checkCancellation()
        guard (0 ..< descriptor.frameCount).contains(index) else {
            throw ImageAnimationError.frameIndexOutOfBounds(
                index: index,
                frameCount: descriptor.frameCount,
            )
        }

        let source = try imageSource()
        defer { CGImageSourceRemoveCacheAtIndex(source, index) }
        let decoded = try source.decodedImage(
            at: index,
            descriptor: descriptor,
            pixelTarget: pixelTarget,
            configuration: configuration,
        )
        try Task.checkCancellation()

        // Detach the 8-bit frame before removing its ImageIO cache entry.
        // UI rendering can then use it independently of this reader.
        let detached = try detachedFrame(decoded)
        try Task.checkCancellation()

        return platformImage(from: detached, scale: displayScale)
    }

    private func imageSource() throws -> CGImageSource {
        if let source { return source }
        guard let (source, reopenedDescriptor) = try ImageDecoder.openSource(from: data),
              reopenedDescriptor.frameCount == descriptor.frameCount,
              reopenedDescriptor.typeIdentifier == descriptor.typeIdentifier
        else {
            throw ImageDecodingError.corruptedData
        }
        self.source = source
        return source
    }

    private func detachedFrame(_ image: CGImage) throws -> CGImage {
        let (bytesPerRow, rowOverflow) = image.width.multipliedReportingOverflow(by: 4)
        let (_, bufferOverflow) = bytesPerRow.multipliedReportingOverflow(by: image.height)
        guard !rowOverflow, !bufferOverflow else {
            throw ImageDecodingError.invalidImageMetadata
        }

        let rgbColorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        guard let colorSpace = rgbColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: image.width,
                  height: image.height,
                  bitsPerComponent: 8,
                  bytesPerRow: bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
              )
        else {
            throw ImageDecodingError.platformImageCreationFailed
        }
        context.draw(
            image,
            in: CGRect(x: 0, y: 0, width: image.width, height: image.height),
        )
        guard let result = context.makeImage() else {
            throw ImageDecodingError.platformImageCreationFailed
        }
        return result
    }
}
