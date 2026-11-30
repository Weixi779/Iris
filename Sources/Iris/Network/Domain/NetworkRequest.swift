//
//  NetworkRequest.swift
//  Iris
//
//  Created by weixi on 2026/8/3.
//  Copyright © 2026 Iris. All rights reserved.
//

/// A cold, type-erased network operation prepared by a client.
///
/// Creating this value must not start response work. Iris invokes the
/// operation when its pipeline starts a new active network resource.
public struct NetworkRequest: Sendable {
    public let identity: Identity
    private let operation: @Sendable () async throws -> NetworkResponse

    public init(
        identity: Identity,
        operation: @escaping @Sendable () async throws -> NetworkResponse,
    ) {
        self.identity = identity
        self.operation = operation
    }

    @concurrent
    func response() async throws -> NetworkResponse {
        try await operation()
    }
}
