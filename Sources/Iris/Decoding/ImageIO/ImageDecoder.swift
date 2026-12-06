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
        guard let source = CGImageSource.open(data),
              let typeIdentifier = CGImageSourceGetType(source) as String?
        else {
            guard !ImageFormatProbe.recognizesRuntimeSupportedFormat(in: data) else {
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
        guard !typeIdentifier.isEmpty else {
            throw ImageDecodingError.invalidImageMetadata
        }

        let input = ImageIODecodeInput(
            data: data,
            source: source,
            frameCount: frameCount,
            geometry: DecodeGeometry(pixelTarget: pixelTarget, displayScale: displayScale),
            configuration: configuration,
        )
        let decoder: any ImageIOAnimationDecoding
        switch ImageFormatProbe.animationKind(
            typeIdentifier: typeIdentifier,
            frameCount: frameCount,
        ) {
        case .none:
            let descriptor = try ImageDescriptor(source: source, frameCount: frameCount)
            return try input.decodedContainer(descriptor: descriptor)
        case .gif:
            decoder = GIFAnimationDecoder()
        case .webP:
            decoder = WebPAnimationDecoder()
        case .unsupported:
            throw ImageDecodingError.animatedImageSupportUnavailable
        }
        return try decoder.decode(input)
    }
}
