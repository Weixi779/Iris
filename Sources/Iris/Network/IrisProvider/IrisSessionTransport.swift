//
//  IrisSessionTransport.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

import Foundation

/// Iris's built-in URLSession transport.
final class IrisSessionTransport: @unchecked Sendable {
    private let maximumResponseByteCount: Int

    private let session: URLSession

    /// Creates and owns a URLSession from a configuration snapshot.
    init(
        configuration: URLSessionConfiguration,
        maximumResponseByteCount: Int,
    ) {
        self.maximumResponseByteCount = maximumResponseByteCount
        session = URLSession(configuration: configuration)
    }

    func send(_ request: URLRequest) async throws -> ImageNetworkResponse {
        try Task.checkCancellation()

        let collector = IrisResponseCollector(
            maximumResponseByteCount: maximumResponseByteCount,
        )
        let task = session.dataTask(with: request)
        task.delegate = collector
        return try await collector.response(for: task)
    }

    static func admissionError(
        expectedContentLength: Int64,
        maximumResponseByteCount: Int,
    ) -> IrisNetworkProvider.Error? {
        guard expectedContentLength > 0,
              expectedContentLength > Int64(maximumResponseByteCount)
        else {
            return nil
        }

        return .declaredContentLengthExceedsLimit(
            maximumResponseByteCount: maximumResponseByteCount,
            declaredContentLength: expectedContentLength,
        )
    }
}
