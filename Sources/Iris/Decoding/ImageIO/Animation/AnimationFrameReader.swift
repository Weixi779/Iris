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
    private let geometry: DecodeGeometry
    private let configuration: ImageDecoderConfiguration

    private var source: CGImageSource?

    init(
        data: Data,
        descriptor: ImageDescriptor,
        geometry: DecodeGeometry,
        configuration: ImageDecoderConfiguration,
    ) {
        self.data = data
        self.descriptor = descriptor
        self.geometry = geometry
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
            pixelTarget: geometry.pixelTarget,
            configuration: configuration,
        )
        try Task.checkCancellation()

        // Detach the 8-bit frame before removing its ImageIO cache entry.
        // UI rendering can then use it independently of this reader.
        let detached = try detachedFrame(decoded)
        try Task.checkCancellation()

        return platformImage(from: detached, scale: geometry.displayScale)
    }

    private func imageSource() throws -> CGImageSource {
        if let source { return source }
        guard let source = CGImageSource.open(data),
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetCount(source) == descriptor.frameCount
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
