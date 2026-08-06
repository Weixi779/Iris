//
//  NetworkStage.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

import Foundation

struct NetworkDataOutput: Sendable {
    let encodedData: EncodedImageData
    let urlResponse: URLResponse?

    init(encodedData: EncodedImageData, urlResponse: URLResponse?) {
        self.encodedData = encodedData
        self.urlResponse = urlResponse
    }
}

/// Pipeline-owned orchestration for request preparation, in-flight sharing,
/// and atomic encoded-data identity publication.
struct NetworkStage: Sendable {
    private let provider: any ImageNetworkProvider
    private let requestWorkPool: WorkPool<ImageNetworkRequestIdentity, NetworkDataOutput>

    init(provider: any ImageNetworkProvider) {
        self.provider = provider
        requestWorkPool = WorkPool()
    }

    func load(
        _ url: URL,
        priority: TaskPriority? = nil
    ) async throws -> NetworkDataOutput {
        do {
            let request = try await provider.request(for: url)
            try Task.checkCancellation()

            let subscription = await requestWorkPool.subscribe(
                to: request.identity,
                priority: priority
            ) {
                let response = try await request.response()
                return Self.makeOutput(from: response)
            }
            return try await subscription.value()
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            throw error
        }
    }

    private static func makeOutput(
        from response: ImageNetworkResponse
    ) -> NetworkDataOutput {
        NetworkDataOutput(
            encodedData: EncodedImageData(
                data: response.data,
                workIdentity: EncodedDataWorkIdentity()
            ),
            urlResponse: response.urlResponse
        )
    }
}
