//
//  ImageDecoder.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

import Foundation
import ImageIO

public struct ImageDecoderConfiguration: Hashable, Sendable {
    public static let defaultMaximumOutputPixelCount: UInt64 = 4_096 * 4_096
    public static let defaultMaximumAnimationFrameCount = 4_096
    public static let `default` = Self(
        uncheckedMaximumOutputPixelCount: defaultMaximumOutputPixelCount,
        uncheckedMaximumAnimationFrameCount: defaultMaximumAnimationFrameCount
    )

    public let maximumOutputPixelCount: UInt64
    public let maximumAnimationFrameCount: Int

    public init(
        maximumOutputPixelCount: UInt64 = defaultMaximumOutputPixelCount,
        maximumAnimationFrameCount: Int = defaultMaximumAnimationFrameCount
    ) throws {
        guard maximumOutputPixelCount > 0 else {
            throw ImageDecoderConfigurationError.invalidMaximumOutputPixelCount
        }
        guard maximumAnimationFrameCount > 0 else {
            throw ImageDecoderConfigurationError.invalidMaximumAnimationFrameCount
        }
        self.maximumOutputPixelCount = maximumOutputPixelCount
        self.maximumAnimationFrameCount = maximumAnimationFrameCount
    }

    private init(
        uncheckedMaximumOutputPixelCount: UInt64,
        uncheckedMaximumAnimationFrameCount: Int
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
        target: CGSize?,
        displayScale: CGFloat
    ) async throws -> ImageContainer? {
        try Task.checkCancellation()
        let outputGeometry: ImageOutputGeometry
        do {
            outputGeometry = try ImageOutputGeometry(
                target: target,
                displayScale: displayScale
            )
        } catch {
            throw ImageDecodingError(error)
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
                outputGeometry: outputGeometry,
                configuration: configuration
            )
        } else {
            nil
        }
        try Task.checkCancellation()
        let decoded = try source.decodedImage(
            at: 0,
            descriptor: descriptor,
            target: outputGeometry.pixelTarget,
            configuration: configuration
        )
        let image = platformImage(
            from: decoded,
            scale: outputGeometry.displayScale
        )
        try Task.checkCancellation()

        guard let animationSource else {
            return ImageContainer(image: image, animation: .poster)
        }
        return ImageContainer(
            image: image,
            animation: .animated(try AnyImageAnimationSource(animationSource))
        )
    }
}

private extension ImageDecodingError {
    init(_ error: ImageOutputGeometryError) {
        self = switch error {
        case .invalidTargetSize:
            .invalidTargetSize
        case .invalidDisplayScale:
            .invalidDisplayScale
        case .pixelDimensionsOverflow:
            .targetPixelDimensionsOverflow
        }
    }
}

extension ImageDecoder {
    static func openSource(
        from data: Data
    ) throws -> (
        source: CGImageSource,
        descriptor: ImageDescriptor
    )? {
        guard let source = CGImageSourceCreateWithData(
            data as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary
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
            frameCount: frameCount
        )
        let descriptor = if animationKind == .gif {
            try ImageDescriptor(
                gifData: data,
                typeIdentifier: typeIdentifier,
                frameCount: frameCount
            )
        } else {
            try ImageDescriptor(
                source: source,
                typeIdentifier: typeIdentifier,
                frameCount: frameCount
            )
        }
        return (source, descriptor)
    }
}
