//
//  ImagePipeline.swift
//  Iris
//
//  Created by weixi on 2026/8/6.
//

import CoreGraphics
import Foundation

/// Coordinates cache, network, decoding and processing through an immutable configuration.
public final class ImagePipeline: Sendable {
    private let networkProvider: any ImageNetworkProvider
    private let decoders: [any ImageDecoding]
    private let imageCache: ImageCache?
    private let dataCache: ImageDataCache?
    private let onDataCacheFailure: @Sendable (ImageDataCacheFailure) -> Void
    private let cachedImageWorkPool = WorkPool<
        CachedImageLoadWorkIdentity,
        CacheLookup<ImageContainer>
    >()
    private let imageWorkPool = WorkPool<
        NetworkImageLoadWorkIdentity,
        ImageContainer
    >()
    private let networkWorkPool = WorkPool<
        ImageNetworkRequestIdentity,
        EncodedImageData
    >()
    private let decodeWorkPool = WorkPool<DecodeWorkIdentity, ImageContainer>()
    private let processWorkPool = WorkPool<ProcessWorkIdentity, ImageContainer>()

    /// Creates a configured Pipeline.
    ///
    /// `decoders` is the complete fallback chain. Iris does not implicitly
    /// append its built-in decoder when a custom chain is supplied.
    ///
    /// Supplying `imageCache` declares its final-result compatibility domain
    /// compatible with this decoder chain, result-affecting processing, and the
    /// provider/account/resource scope represented by `networkProvider` for
    /// equal image keys. Supplying `dataCache` likewise declares that its
    /// encoded-resource domain is compatible with `networkProvider` for equal
    /// data keys. Both caches can be queried before the Provider prepares
    /// authentication or request headers. Incompatible scopes require stable
    /// namespaced keys or distinct physical stores or keyspaces; separate
    /// endpoint instances are not enough.
    ///
    /// Data-cache read failures fall back to Network; write failures preserve
    /// the decoded result. Each failed operation is reported once through
    /// `onDataCacheFailure`, or the system log when it is `nil`. The callback
    /// runs synchronously on the shared work's execution context, may be called
    /// concurrently, and should return promptly. Cancellation, decoding and
    /// processing errors remain terminal. Direct cache operations still throw.
    public init(
        networkProvider: any ImageNetworkProvider,
        decoders: [any ImageDecoding] = [ImageDecoder()],
        imageCache: ImageCache? = nil,
        dataCache: ImageDataCache? = nil,
        onDataCacheFailure: (@Sendable (ImageDataCacheFailure) -> Void)? = nil
    ) {
        self.networkProvider = networkProvider
        self.decoders = decoders
        self.imageCache = imageCache
        self.dataCache = dataCache
        self.onDataCacheFailure = onDataCacheFailure ?? ImageDataCacheFailure.log
    }

    public func image(for request: ImageRequest) async throws -> ImageContainer {
        do {
            try Task.checkCancellation()

            let imageCacheAccess = imageCache?.access(for: request)

            if let image = try cachedImage(using: imageCacheAccess) {
                return Self.posterContainer(for: image)
            }

            let dataCacheAccess = dataCache?.access(for: request.url)

            if let dataCacheAccess {
                let identity = CachedImageLoadWorkIdentity(
                    dataCache: dataCacheAccess.identity,
                    imageCache: imageCacheAccess?.identity,
                    pixelTarget: request.pixelTarget,
                    displayScale: request.displayScale,
                    processorIdentifiers: request.processorIdentifiers
                )
                let subscription = await cachedImageWorkPool.subscribe(
                    to: identity
                ) { [self] in
                    try await loadCachedImage(
                        for: request,
                        imageCache: imageCacheAccess,
                        dataCache: dataCacheAccess
                    )
                }

                switch try await subscription.value() {
                case let .hit(container):
                    return container
                case .miss:
                    break
                }
            }

            try Task.checkCancellation()
            let networkRequest = try await networkProvider.request(
                for: request.url
            )
            try Task.checkCancellation()

            let identity = NetworkImageLoadWorkIdentity(
                networkRequestIdentity: networkRequest.identity,
                dataCache: dataCacheAccess?.identity,
                imageCache: imageCacheAccess?.identity,
                pixelTarget: request.pixelTarget,
                displayScale: request.displayScale,
                processorIdentifiers: request.processorIdentifiers
            )
            let subscription = await imageWorkPool.subscribe(
                to: identity
            ) { [self] in
                if let image = try cachedImage(using: imageCacheAccess) {
                    return Self.posterContainer(for: image)
                }

                try Task.checkCancellation()
                let encodedData = try await loadEncodedData(
                    using: networkRequest
                )
                try Task.checkCancellation()

                let decoded = try await decode(encodedData, for: request)
                try Task.checkCancellation()

                if let dataCacheAccess {
                    do {
                        try await dataCacheAccess.insert(encodedData.data)
                    } catch {
                        try reportDataCacheFailure(
                            error,
                            operation: .write,
                            url: request.url
                        )
                    }
                    try Task.checkCancellation()
                }

                // Keep valid encoded bytes even when a later transformation
                // fails. Decoding failures still prevent Data Cache admission.
                let container = try await process(decoded, encodedData: encodedData, for: request)

                try storePoster(
                    from: container,
                    using: imageCacheAccess
                )
                return container
            }
            return try await subscription.value()
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            throw error
        }
    }

    private func loadCachedImage(
        for request: ImageRequest,
        imageCache: ImageCacheAccess?,
        dataCache: ImageDataCacheAccess
    ) async throws -> CacheLookup<ImageContainer> {
        if let image = try cachedImage(using: imageCache) {
            return .hit(Self.posterContainer(for: image))
        }

        try Task.checkCancellation()
        let cachedData: Data?
        do {
            cachedData = try await dataCache.value()
        } catch {
            try reportDataCacheFailure(error, operation: .read, url: request.url)
            return .miss
        }
        guard let data = cachedData else {
            try Task.checkCancellation()
            return .miss
        }
        try Task.checkCancellation()

        let encodedData = EncodedImageData(data: data, workIdentity: EncodedDataWorkIdentity())
        let decoded = try await decode(encodedData, for: request)
        let container = try await process(decoded, encodedData: encodedData, for: request)
        try Task.checkCancellation()

        try storePoster(from: container, using: imageCache)
        return .hit(container)
    }

    private func reportDataCacheFailure(
        _ error: any Error,
        operation: ImageDataCacheFailure.Operation,
        url: URL
    ) throws {
        if error is CancellationError {
            throw error
        }
        onDataCacheFailure(
            ImageDataCacheFailure(operation: operation, url: url, error: error)
        )
        try Task.checkCancellation()
    }

    private func cachedImage(
        using cache: ImageCacheAccess?
    ) throws -> PlatformImage? {
        try Task.checkCancellation()
        guard let cache else { return nil }

        let image = cache.value()
        try Task.checkCancellation()
        return image
    }

    private func storePoster(
        from container: ImageContainer,
        using cache: ImageCacheAccess?
    ) throws {
        try Task.checkCancellation()
        guard let cache else { return }

        if case .poster = container.animation {
            cache.insert(container.image)
            try Task.checkCancellation()
        }
    }

    private static func posterContainer(for image: PlatformImage) -> ImageContainer {
        ImageContainer(image: image, animation: .poster)
    }

    private func loadEncodedData(
        using request: ImageNetworkRequest
    ) async throws -> EncodedImageData {
        try Task.checkCancellation()

        let subscription = await networkWorkPool.subscribe(
            to: request.identity
        ) {
            let response = try await request.response()
            try Task.checkCancellation()
            return EncodedImageData(
                data: response.data,
                workIdentity: EncodedDataWorkIdentity()
            )
        }
        return try await subscription.value()
    }

    /// The explicit Network-to-Decode handoff. A Consumer already cancelled
    /// when byte delivery completes is rejected before Decode subscription.
    func decode(
        _ encodedData: EncodedImageData,
        for request: ImageRequest
    ) async throws -> ImageContainer {
        try Task.checkCancellation()

        let identity = DecodeWorkIdentity(
            encodedData: encodedData.workIdentity,
            pixelTarget: request.pixelTarget,
            displayScale: request.displayScale
        )
        let decoders = decoders
        let subscription = await decodeWorkPool.subscribe(to: identity) {
            try await Self.runDecoderChain(
                encodedData.data,
                pixelTarget: request.pixelTarget,
                displayScale: request.displayScale,
                using: decoders
            )
        }
        return try await subscription.value()
    }

    private static func runDecoderChain(
        _ data: Data,
        pixelTarget: PixelSize?,
        displayScale: CGFloat,
        using decoders: [any ImageDecoding]
    ) async throws -> ImageContainer {
        try Task.checkCancellation()
        for decoder in decoders {
            if let container = try await decoder.decode(
                data,
                pixelTarget: pixelTarget,
                displayScale: displayScale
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
    func process(
        _ container: ImageContainer,
        encodedData: EncodedImageData,
        for request: ImageRequest
    ) async throws -> ImageContainer {
        try Task.checkCancellation()
        guard !request.processors.isEmpty else { return container }
        guard case .poster = container.animation,
              !container.image.isStandardPlatformAnimation else {
            throw ImageProcessingError.unsupportedAnimation
        }
        let identity = ProcessWorkIdentity(
            decode: DecodeWorkIdentity(encodedData: encodedData.workIdentity,
                                       pixelTarget: request.pixelTarget,
                                       displayScale: request.displayScale),
            processorIdentifiers: request.processorIdentifiers
        )
        let subscription = await processWorkPool.subscribe(to: identity) {
            var image = container.image
            for processor in request.processors {
                image = try await processor.process(image)
            }
            try Task.checkCancellation()
            return ImageContainer(image: image, animation: .poster)
        }
        return try await subscription.value()
    }
}

private enum CacheLookup<Output: Sendable>: Sendable {
    case hit(Output)
    case miss
}

/// Identifies one complete Cache-only load before Provider preparation.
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
    let networkRequestIdentity: ImageNetworkRequestIdentity
    let dataCache: ImageDataCacheAccessIdentity?
    let imageCache: ImageCacheAccessIdentity?
    let pixelTarget: PixelSize?
    let displayScale: CGFloat
    let processorIdentifiers: [String]
}

struct DecodeWorkIdentity: Hashable, Sendable {
    let encodedData: EncodedDataWorkIdentity
    let pixelTarget: PixelSize?
    let displayScale: CGFloat
}

private struct ProcessWorkIdentity: Hashable, Sendable {
    let decode: DecodeWorkIdentity
    let processorIdentifiers: [String]
}
