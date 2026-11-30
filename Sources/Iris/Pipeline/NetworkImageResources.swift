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
        let decodes = InFlightTasks<DecodeGeometry, Decoded>()
        var download: Task<Void, Never>?
        var downloadWaiters = TaskWaiters<EncodedImageData>()
        var result: Result<EncodedImageData, any Error>?
    }

    private var resources: [NetworkRequest.Identity: Resource] = [:]
    private var nextRegistrationObserver: (@Sendable () -> Void)?

    // A synchronous checkpoint for tests that cancel a caller immediately after a join.
    func observeNextDecodeRegistration(_ observer: @escaping @Sendable () -> Void) {
        nextRegistrationObserver = observer
    }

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
                    let source = try await downloadedSource(in: resource)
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
        if let observer = nextRegistrationObserver {
            nextRegistrationObserver = nil
            observer()
        }
        return try await waiter.value(isolation: self)
    }

    private func downloadedSource(in resource: Resource) async throws -> EncodedImageData {
        if let result = resource.result { return try result.get() }
        let waiter = resource.downloadWaiters.join()
        defer { resource.downloadWaiters.leave(waiter) }
        return try await waiter.value(isolation: self)
    }

    private func startResource(for request: NetworkRequest) -> Resource {
        let resource = Resource()
        resources[request.identity] = resource
        resource.download = Task {
            let result: Result<EncodedImageData, any Error>
            do {
                try Task.checkCancellation()
                let response = try await request.response()
                try Task.checkCancellation()
                result = .success(EncodedImageData(data: response.data, workIdentity: EncodedDataWorkIdentity()))
            } catch {
                // New demand can retry before the failed generation's waiters unwind.
                if resources[request.identity] === resource {
                    resources.removeValue(forKey: request.identity)
                }
                result = .failure(error)
            }
            resource.download = nil
            resource.result = result
            resource.downloadWaiters.finish(with: result)
        }
        return resource
    }

    private func retireIfIdle(_ resource: Resource, for key: NetworkRequest.Identity) {
        guard resource.decodes.isEmpty, resources[key] === resource else { return }
        resources.removeValue(forKey: key)
        resource.download?.cancel()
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
