//
//  ImagePipeline.swift
//  Iris
//
//  Created by weixi on 2026/8/6.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics
import Foundation

/// Coordinates cache, network, decoding and processing through an immutable configuration.
public final class ImagePipeline: Sendable {
    private let networkClient: any NetworkClient
    private let decoders: [any ImageDecoding]
    private let imageCache: ImageCache?
    private let dataCache: ImageDataCache?
    private let onDataCacheFailure: @Sendable (ImageDataCacheFailure) -> Void
    private let cachedImageCoalescer = KeyedTaskCoalescer<
        CachedImageLoadWorkIdentity,
        CacheLookup<ImageContainer>,
    >()
    private let imageCoalescer = KeyedTaskCoalescer<
        NetworkImageLoadWorkIdentity,
        ImageContainer,
    >()
    let networkResources = NetworkImageResources()
    private let processCoalescer = KeyedTaskCoalescer<ProcessWorkIdentity, ImageContainer>()

    @MainActor
    package private(set) lazy var animationFramePool = ImageAnimationFramePool(memory: imageCache?.memoryBudget)

    /// Creates a configured Pipeline.
    ///
    /// `decoders` is the complete fallback chain. Iris does not implicitly
    /// append its built-in decoder when a custom chain is supplied.
    ///
    /// Supplying `imageCache` declares its final-result compatibility domain
    /// compatible with this decoder chain, result-affecting processing, and the
    /// client/account/resource scope represented by `networkClient` for
    /// equal image keys. Supplying `dataCache` likewise declares that its
    /// encoded-resource domain is compatible with `networkClient` for equal
    /// data keys. Both caches can be queried before the Client prepares
    /// authentication or request headers. Incompatible scopes require stable
    /// namespaced keys or distinct physical stores or keyspaces; separate
    /// endpoint instances are not enough.
    /// A cache configured with an `ImageMemoryBudget` belongs to one Pipeline.
    ///
    /// Data-cache read failures fall back to Network; write failures preserve
    /// the decoded result. Each failed operation is reported once through
    /// `onDataCacheFailure`, or the system log when it is `nil`. The callback
    /// runs synchronously on the shared work's execution context, may be called
    /// concurrently, and should return promptly. Cancellation, decoding and
    /// processing errors remain terminal. Direct cache operations still throw.
    public init(
        networkClient: any NetworkClient,
        decoders: [any ImageDecoding] = [ImageDecoder()],
        imageCache: ImageCache? = nil,
        dataCache: ImageDataCache? = nil,
        onDataCacheFailure: (@Sendable (ImageDataCacheFailure) -> Void)? = nil,
    ) {
        imageCache?.memoryBudget?.bindToPipeline()
        self.networkClient = networkClient
        self.decoders = decoders
        self.imageCache = imageCache
        self.dataCache = dataCache
        self.onDataCacheFailure = onDataCacheFailure ?? ImageDataCacheFailure.log
    }

    public func image(for request: ImageRequest) async throws -> ImageContainer {
        do {
            try Task.checkCancellation()

            var cache = LoadCache(image: imageCache?.access(for: request))
            if let container = try cache.cachedImage() { return container }

            cache.data = dataCache?.access(for: request.url)
            if case let .hit(container) = try await loadCachedImage(for: request, cache: cache) {
                return container
            }
            return try await loadNetworkImage(for: request, cache: cache)
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            throw error
        }
    }

    /// Reads a final result from the built-in memory cache before the view starts its task.
    @MainActor
    package func cachedImageForPresentation(for request: ImageRequest) -> ImageContainer? {
        guard !Task.isCancelled, let imageCache, imageCache.supportsImmediateRead else { return nil }
        let container = imageCache.value(for: request)
        return Task.isCancelled ? nil : container
    }

    private func loadCachedImage(for request: ImageRequest, cache: LoadCache) async throws -> CacheLookup<ImageContainer> {
        guard let dataCache = cache.data else { return .miss }

        let identity = CachedImageLoadWorkIdentity(
            dataCache: dataCache.identity,
            imageCache: cache.image?.identity,
            pixelTarget: request.pixelTarget,
            displayScale: request.displayScale,
            processorIdentifiers: request.processorIdentifiers,
        )
        return try await cachedImageCoalescer.run(key: identity) { [self] in
            if let container = try cache.cachedImage() { return .hit(container) }

            try Task.checkCancellation()
            let cachedData: Data?
            do {
                cachedData = try await dataCache.value()
            } catch {
                try reportDataCacheFailure(error, operation: .read, url: request.url)
                return .miss
            }
            try Task.checkCancellation()
            guard let data = cachedData else { return .miss }

            let source = EncodedDataWorkIdentity()
            let decoded = try await decode(data, for: DecodeGeometry(request))
            let container = try await process(decoded, source: source, for: request)
            try cache.storeImage(container)
            return .hit(container)
        }
    }

    private func loadNetworkImage(for request: ImageRequest, cache: LoadCache) async throws -> ImageContainer {
        try Task.checkCancellation()
        let networkRequest = try await networkClient.request(for: request.url)
        try Task.checkCancellation()

        let identity = NetworkImageLoadWorkIdentity(
            networkRequestIdentity: networkRequest.identity,
            dataCache: cache.data?.identity,
            imageCache: cache.image?.identity,
            pixelTarget: request.pixelTarget,
            displayScale: request.displayScale,
            processorIdentifiers: request.processorIdentifiers,
        )
        return try await imageCoalescer.run(key: identity) { [self] in
            if let container = try cache.cachedImage() { return container }

            let decoded = try await loadNetworkBase(using: networkRequest, for: request, dataCache: cache.data)
            let container = try await process(decoded.image, source: decoded.source, for: request)
            try cache.storeImage(container)
            return container
        }
    }

    private func reportDataCacheFailure(
        _ error: any Error,
        operation: ImageDataCacheFailure.Operation,
        url: URL,
    ) throws {
        if error is CancellationError {
            throw error
        }
        onDataCacheFailure(
            ImageDataCacheFailure(operation: operation, url: url, error: error),
        )
        try Task.checkCancellation()
    }

    private func loadNetworkBase(
        using networkRequest: NetworkRequest,
        for request: ImageRequest,
        dataCache: ImageDataCacheAccess?,
    ) async throws -> (image: ImageContainer, source: EncodedDataWorkIdentity) {
        let geometry = DecodeGeometry(request)
        let decoded = try await networkResources.load(networkRequest, geometry: geometry) { [self] data in
            try await decode(data, for: geometry)
        }
        try Task.checkCancellation()

        // Valid source bytes are admitted even if a later processor fails.
        if let dataCache {
            do {
                try await dataCache.insert(decoded.source.data)
            } catch {
                try reportDataCacheFailure(error, operation: .write, url: request.url)
            }
            try Task.checkCancellation()
        }
        return (decoded.image, decoded.source.workIdentity)
    }

    @concurrent
    func decode(_ data: Data, for geometry: DecodeGeometry) async throws -> ImageContainer {
        try Task.checkCancellation()
        for decoder in decoders {
            if let container = try await decoder.decode(
                data,
                pixelTarget: geometry.pixelTarget,
                displayScale: geometry.displayScale,
            ) {
                try Task.checkCancellation()
                return container
            }
            try Task.checkCancellation()
        }
        throw ImageDecodingError.unsupportedFormat
    }

    /// Shares a complete chain only for the same encoded work and decode
    /// geometry. Different chains may still share Network and Decode work.
    private func process(
        _ container: ImageContainer,
        source: EncodedDataWorkIdentity,
        for request: ImageRequest,
    ) async throws -> ImageContainer {
        try Task.checkCancellation()
        guard !request.processors.isEmpty else { return container }
        guard container.animation == nil,
              !container.image.isStandardPlatformAnimation else {
            throw ImageProcessingError.unsupportedAnimation
        }
        let identity = ProcessWorkIdentity(
            decode: DecodeWorkIdentity(encodedData: source, geometry: DecodeGeometry(request)),
            processorIdentifiers: request.processorIdentifiers,
        )
        return try await processCoalescer.run(key: identity) {
            var image = container.image
            for processor in request.processors {
                image = try await processor.process(image)
            }
            try Task.checkCancellation()
            return ImageContainer(image: image)
        }
    }
}

/// Only complete image loads use these accesses. Inner Network, Decode and
/// Process work can be shared by loads with different cache destinations.
private struct LoadCache: Sendable {
    let image: ImageCacheAccess?
    var data: ImageDataCacheAccess?

    func cachedImage() throws -> ImageContainer? {
        try Task.checkCancellation()
        guard let image else { return nil }
        let container = image.value()
        try Task.checkCancellation()
        return container
    }

    func storeImage(_ container: ImageContainer) throws {
        try Task.checkCancellation()
        if let image {
            image.insert(container)
            try Task.checkCancellation()
        }
    }
}

private enum CacheLookup<Output: Sendable>: Sendable {
    case hit(Output)
    case miss
}

/// Identifies one complete Cache-only load before Client preparation.
private struct CachedImageLoadWorkIdentity: Hashable, Sendable {
    let dataCache: ImageDataCacheAccessIdentity
    let imageCache: ImageCacheAccessIdentity?
    let pixelTarget: PixelSize?
    let displayScale: CGFloat
    let processorIdentifiers: [String]
}

/// Identifies one complete network-capable load inside this Pipeline.
///
/// Cache access identities constrain result sharing and write side effects,
/// but never authorize two network operations to merge.
private struct NetworkImageLoadWorkIdentity: Hashable, Sendable {
    let networkRequestIdentity: NetworkRequest.Identity
    let dataCache: ImageDataCacheAccessIdentity?
    let imageCache: ImageCacheAccessIdentity?
    let pixelTarget: PixelSize?
    let displayScale: CGFloat
    let processorIdentifiers: [String]
}

struct DecodeWorkIdentity: Hashable, Sendable {
    let encodedData: EncodedDataWorkIdentity
    let geometry: DecodeGeometry
}

private struct ProcessWorkIdentity: Hashable, Sendable {
    let decode: DecodeWorkIdentity
    let processorIdentifiers: [String]
}
