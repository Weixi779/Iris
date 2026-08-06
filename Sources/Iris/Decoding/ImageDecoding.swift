//
//  ImageDecoding.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

import Foundation

/// A format-specific partial decoder in an ordered decode recipe.
///
/// Returning `nil` means the decoder does not support the input and allows the
/// next decoder to run. Once a decoder recognizes the format, failures must be
/// thrown so corrupt or rejected data cannot silently fall through.
public protocol ImageDecoding: Sendable {
    func decode(
        _ data: Data,
        size: ImageDecodingSize?
    ) async throws -> ImageContainer?
}

/// A complete, ordered `Data` to `ImageContainer` operation.
///
/// The caller owns the identity contract: equal identities assert that the
/// size, decoder order, and every output-affecting decoder configuration are
/// equivalent for in-flight work sharing.
public struct ImageDecodeRecipe: Sendable {
    public let identity: ImageDecodeRecipeIdentity

    private let operation: @Sendable (Data) async throws -> ImageContainer

    public init(
        identity: ImageDecodeRecipeIdentity,
        size: ImageDecodingSize? = nil,
        decoders: [any ImageDecoding]
    ) {
        self.identity = identity
        operation = { data in
            for decoder in decoders {
                if let container = try await decoder.decode(data, size: size) {
                    return container
                }
            }
            throw ImageDecodingError.unsupportedFormat
        }
    }
}

extension ImageDecodeRecipe {
    func decode(_ data: Data) async throws -> ImageContainer {
        try await operation(data)
    }
}

public enum ImageDecodingError: Error, Equatable, Sendable {
    case unsupportedFormat
    case corruptedData
    case invalidImageMetadata
    case resourceLimitExceeded(maximumPixelCount: UInt64, requestedPixelCount: UInt64)
    case unexpectedOutputDimensions
    case platformImageCreationFailed
    case animatedImageSupportUnavailable
}
