//
//  ImageNetworkRequest.swift
//  Iris
//
//  Created by weixi on 2026/8/3.
//

/// A cold, type-erased network operation prepared by a provider.
///
/// Creating this value must not start response work. Iris invokes the
/// operation only after the request enters its pipeline-owned coalescer.
public struct ImageNetworkRequest: Sendable {
    public let identity: ImageNetworkRequestIdentity
    private let operation: @Sendable () async throws -> ImageNetworkResponse

    public init(
        identity: ImageNetworkRequestIdentity,
        operation: @escaping @Sendable () async throws -> ImageNetworkResponse,
    ) {
        self.identity = identity
        self.operation = operation
    }

    func response() async throws -> ImageNetworkResponse {
        try await operation()
    }
}
