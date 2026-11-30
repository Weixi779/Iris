//
//  ImageDecoder.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import ImageIO

public struct ImageDecoderConfiguration: Hashable, Sendable {
    public static let defaultMaximumOutputPixelCount: UInt64 = 4_096 * 4_096
    public static let defaultMaximumAnimationFrameCount = 4_096
    public static let `default` = Self(
        uncheckedMaximumOutputPixelCount: defaultMaximumOutputPixelCount,
        uncheckedMaximumAnimationFrameCount: defaultMaximumAnimationFrameCount,
    )

    public let maximumOutputPixelCount: UInt64
    public let maximumAnimationFrameCount: Int

    public init(
        maximumOutputPixelCount: UInt64 = defaultMaximumOutputPixelCount,
        maximumAnimationFrameCount: Int = defaultMaximumAnimationFrameCount,
    ) throws(ImageDecoderConfigurationError) {
        guard maximumOutputPixelCount > 0 else {
            throw .invalidMaximumOutputPixelCount
        }
        guard maximumAnimationFrameCount > 0 else {
            throw .invalidMaximumAnimationFrameCount
        }
        self.maximumOutputPixelCount = maximumOutputPixelCount
        self.maximumAnimationFrameCount = maximumAnimationFrameCount
    }

    private init(
        uncheckedMaximumOutputPixelCount: UInt64,
        uncheckedMaximumAnimationFrameCount: Int,
    ) {
        maximumOutputPixelCount = uncheckedMaximumOutputPixelCount
        maximumAnimationFrameCount = uncheckedMaximumAnimationFrameCount
    }
}

public enum ImageDecoderConfigurationError: Error, Equatable, Sendable {
    case invalidMaximumOutputPixelCount
    case invalidMaximumAnimationFrameCount
}

public struct ImageDecoder: ImageDecoding {
    public let configuration: ImageDecoderConfiguration

    public init(configuration: ImageDecoderConfiguration = .default) {
        self.configuration = configuration
    }

    @concurrent
    public func decode(
        _ data: Data,
        pixelTarget: PixelSize?,
        displayScale: CGFloat,
    ) async throws -> ImageContainer? {
        try Task.checkCancellation()
        guard displayScale.isFinite, displayScale > 0 else {
            throw ImageDecodingError.invalidDisplayScale
        }
        guard let (source, descriptor) = try Self.openSource(from: data) else {
            return nil
        }
        let animationKind = descriptor.animationKind
        guard animationKind != .unsupported else {
            throw ImageDecodingError.animatedImageSupportUnavailable
        }
        let animationSource: IrisAnimationSource? = if animationKind == .gif {
            try IrisAnimationSource(
                data: data,
                source: source,
                descriptor: descriptor,
                pixelTarget: pixelTarget,
                displayScale: displayScale,
                configuration: configuration,
            )
        } else {
            nil
        }
        try Task.checkCancellation()
        let decoded = try source.decodedImage(
            at: 0,
            descriptor: descriptor,
            pixelTarget: pixelTarget,
            configuration: configuration,
        )
        let image = platformImage(
            from: decoded,
            scale: displayScale,
        )
        try Task.checkCancellation()

        guard let animationSource else {
            return ImageContainer(image: image, animation: .poster)
        }
        return ImageContainer(
            image: image,
            animation: .animated(try AnyImageAnimationSource(animationSource)),
        )
    }
}

extension ImageDecoder {
    static func openSource(
        from data: Data,
    ) throws -> (
        source: CGImageSource,
        descriptor: ImageDescriptor,
    )? {
        guard let source = CGImageSourceCreateWithData(
            data as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary,
        ) else {
            if ImageFormatProbe.recognizesRuntimeSupportedFormat(in: data) {
                throw ImageDecodingError.corruptedData
            }
            return nil
        }

        guard let typeIdentifier = CGImageSourceGetType(source) as String? else {
            if ImageFormatProbe.recognizesRuntimeSupportedFormat(in: data) {
                throw ImageDecodingError.corruptedData
            }
            return nil
        }
        guard CGImageSourceGetStatus(source) == .statusComplete else {
            throw ImageDecodingError.corruptedData
        }

        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0 else {
            throw ImageDecodingError.corruptedData
        }

        let animationKind = ImageFormatProbe.animationKind(
            typeIdentifier: typeIdentifier,
            frameCount: frameCount,
        )
        let descriptor = if animationKind == .gif {
            try ImageDescriptor(
                gifData: data,
                typeIdentifier: typeIdentifier,
                frameCount: frameCount,
            )
        } else {
            try ImageDescriptor(
                source: source,
                typeIdentifier: typeIdentifier,
                frameCount: frameCount,
            )
        }
        return (source, descriptor)
    }
}
