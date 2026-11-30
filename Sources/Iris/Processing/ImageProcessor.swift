//
//  ImageProcessor.swift
//  Iris
//
//  Created by weixi on 2026/9/12.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

/// An immutable description of one deterministic static-image transformation.
///
/// The identifier must be stable and include the operation's namespace, version,
/// and every result-affecting parameter. Equal identifiers promise interchangeable
/// operations; Iris uses them for request equality, caching and shared work.
/// Do not use `hashValue`, object addresses or transient authentication values.
///
/// The operation must not mutate its input: other processing chains may share
/// the same decoded image. Return a static image with the intended display scale.
/// It has no main-actor guarantee and should cooperate with task cancellation.
public struct ImageProcessor: Hashable, Sendable {
    public let identifier: String
    private let operation: @Sendable (PlatformImage) async throws -> PlatformImage

    public init(
        identifier: String,
        process: @escaping @Sendable (PlatformImage) async throws -> PlatformImage,
    ) {
        precondition(!identifier.isEmpty, "A processor identifier must not be empty")
        self.identifier = identifier
        operation = process
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.identifier == rhs.identifier
    }

    public func hash(into hasher: inout Hasher) { hasher.combine(identifier) }

    func process(_ image: PlatformImage) async throws -> PlatformImage {
        try Task.checkCancellation()
        let output: PlatformImage
        do {
            output = try await operation(image)
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw ImageProcessingError.failed(identifier: identifier, underlyingError: error)
        }
        try Task.checkCancellation()
        guard !output.isStandardPlatformAnimation else {
            throw ImageProcessingError.animatedOutput(identifier: identifier)
        }
        return output
    }
}

public enum ImageProcessingError: Error, Sendable {
    /// Processing currently supports only static input; animation is preserved
    /// for requests with an empty processor chain.
    case unsupportedAnimation
    case animatedOutput(identifier: String)
    case failed(identifier: String, underlyingError: any Error)
}
