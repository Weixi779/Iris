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

actor AnimationFrameReader: ImageAnimationSession {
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

    func frame(at index: Int) async throws -> ImageAnimationFrame {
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

        // A GIF is an 8-bit display format. Rendering into a new RGB buffer
        // detaches the frame from CGImageSource before its cache entry is
        // removed, avoiding cross-thread source access by later UI rendering.
        let detached = try detachedGIFFrame(decoded)
        try Task.checkCancellation()

        return ImageAnimationFrame(
            image: platformImage(
                from: detached,
                scale: displayScale,
            ),
        )
    }

    private func imageSource() throws -> CGImageSource {
        if let source { return source }
        guard let (source, reopenedDescriptor) = try ImageDecoder.openSource(from: data),
              reopenedDescriptor.frameCount == descriptor.frameCount,
              reopenedDescriptor.animationKind == .gif
        else {
            throw ImageDecodingError.corruptedData
        }
        self.source = source
        return source
    }

    private func detachedGIFFrame(_ image: CGImage) throws -> CGImage {
        let (bytesPerRow, rowOverflow) = image.width.multipliedReportingOverflow(by: 4)
        let (_, bufferOverflow) = bytesPerRow.multipliedReportingOverflow(by: image.height)
        guard !rowOverflow, !bufferOverflow else {
            throw ImageDecodingError.invalidImageMetadata
        }

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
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
