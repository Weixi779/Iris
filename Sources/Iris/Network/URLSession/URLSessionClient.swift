//
//  URLSessionClient.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

/// A GET client backed by an owned, stateless URLSession.
public struct URLSessionClient: NetworkClient {
    public static var defaultMaximumResponseByteCount: Int {
        let physicalMemoryLimit = ProcessInfo.processInfo.physicalMemory / 10
        return max(1, Int(min(200 * 1_024 * 1_024, physicalMemoryLimit)))
    }

    private let session: URLSession
    private let byteLimit: Int

    public init() {
        self.init(
            configuration: Self.statelessConfiguration(),
            maximumResponseByteCount: Self.defaultMaximumResponseByteCount,
        )
    }

    public init(maximumResponseByteCount: Int) throws {
        guard maximumResponseByteCount > 0 else {
            throw NetworkError.invalidMaximumResponseByteCount(maximumResponseByteCount)
        }
        self.init(
            configuration: Self.statelessConfiguration(),
            maximumResponseByteCount: maximumResponseByteCount,
        )
    }

    init(configuration: URLSessionConfiguration, maximumResponseByteCount: Int) {
        session = URLSession(configuration: configuration)
        byteLimit = maximumResponseByteCount
    }

    public func request(for url: URL) async throws -> NetworkRequest {
        var urlRequest = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
        )
        urlRequest.httpMethod = "GET"
        let preparedRequest = urlRequest
        return NetworkRequest(identity: .init(url)) {
            try Self.validate(await send(preparedRequest))
        }
    }

    private func send(_ request: URLRequest) async throws -> NetworkResponse {
        try Task.checkCancellation()
        let cancellation = Cancellation()

        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let task = session.dataTask(with: request)
                    task.delegate = ResponseCollector(byteLimit: byteLimit) { result in
                        continuation.resume(with: result)
                    }
                    cancellation.forward(to: task)
                    task.resume()
                }
            } onCancel: {
                cancellation.cancel()
            }
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            throw error
        }
    }

    private static func validate(
        _ response: NetworkResponse,
    ) throws -> NetworkResponse {
        if let httpResponse = response.urlResponse as? HTTPURLResponse,
           !(200..<300).contains(httpResponse.statusCode)
        {
            throw NetworkError.unacceptableHTTPStatus(httpResponse)
        }
        return response
    }

    static func statelessConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = nil
        return configuration
    }

    /// Remembers cancellation until the task's completion callback is ready.
    /// The lock protects registration against the caller's cancellation handler.
    final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionTask?
        private var isCancelled = false

        func forward(to task: URLSessionTask) {
            let isCancelled = lock.withLock {
                self.task = task
                return self.isCancelled
            }
            if isCancelled { task.cancel() }
        }

        func cancel() {
            let task = lock.withLock {
                isCancelled = true
                return self.task
            }
            task?.cancel()
        }
    }
}
