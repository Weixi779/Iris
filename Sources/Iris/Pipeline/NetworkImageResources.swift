//
//  NetworkImageResources.swift
//  Iris
//
//  Created by weixi on 2026/11/30.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

/// A downloaded input remains discoverable while at least one requested decode is active.
actor NetworkImageResources {
    struct Decoded: Sendable {
        let source: EncodedImageData
        let image: ImageContainer
    }

    private final class Resource {
        let identity: EncodedDataWorkIdentity
        let download: Task<EncodedImageData, any Error>
        let decodes = InFlightTasks<DecodeGeometry, Decoded>()

        init(identity: EncodedDataWorkIdentity, download: Task<EncodedImageData, any Error>) {
            self.identity = identity
            self.download = download
        }
    }

    private var resources: [NetworkRequest.Identity: Resource] = [:]

    func load(
        _ request: NetworkRequest,
        geometry: DecodeGeometry,
        decode: @escaping @Sendable (Data) async throws -> ImageContainer,
    ) async throws -> Decoded {
        try Task.checkCancellation()
        let key = request.identity
        let resource = resources[key] ?? startResource(for: request)
        let waiter = resource.decodes.join(geometry) { execution in
            Task {
                let result: Result<Decoded, any Error>
                do {
                    let source = try await resource.download.value
                    try Task.checkCancellation()
                    let image = try await decode(source.data)
                    result = .success(Decoded(source: source, image: image))
                } catch {
                    result = .failure(error)
                }
                resource.decodes.finish(execution, for: geometry, with: result)
                retireIfIdle(resource, for: key)
            }
        }
        defer {
            resource.decodes.leave(waiter, for: geometry)
            retireIfIdle(resource, for: key)
        }
        return try await waiter.value(isolation: self)
    }

    private func startResource(for request: NetworkRequest) -> Resource {
        let identity = EncodedDataWorkIdentity()
        let download = Task {
            do {
                try Task.checkCancellation()
                let response = try await request.response()
                try Task.checkCancellation()
                return EncodedImageData(data: response.data, workIdentity: identity)
            } catch {
                // New demand can retry before the failed generation's waiters unwind.
                if resources[request.identity]?.identity == identity {
                    resources.removeValue(forKey: request.identity)
                }
                throw error
            }
        }
        let resource = Resource(identity: identity, download: download)
        resources[request.identity] = resource
        return resource
    }

    private func retireIfIdle(_ resource: Resource, for key: NetworkRequest.Identity) {
        guard resource.decodes.isEmpty, resources[key] === resource else { return }
        resources.removeValue(forKey: key)
        resource.download.cancel()
    }
}

struct DecodeGeometry: Hashable, Sendable {
    let pixelTarget: PixelSize?
    let displayScale: CGFloat

    init(_ request: ImageRequest) {
        pixelTarget = request.pixelTarget
        displayScale = request.displayScale
    }
}
