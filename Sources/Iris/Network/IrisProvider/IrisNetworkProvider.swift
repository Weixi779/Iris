//
//  IrisNetworkProvider.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

import Foundation

/// Iris's built-in GET provider backed by an owned, stateless URLSession.
public struct IrisNetworkProvider: ImageNetworkProvider {
    /// A failure actively produced by Iris's built-in network provider.
    ///
    /// Errors originating from URLSession and task cancellation are preserved
    /// instead of being wrapped in this type.
    public enum Error: Swift.Error, Sendable {
        case invalidMaximumResponseByteCount(Int)
        case missingResponse
        case declaredContentLengthExceedsLimit(
            maximumResponseByteCount: Int,
            declaredContentLength: Int64,
        )
        case accumulatedBytesExceedLimit(
            maximumResponseByteCount: Int,
            receivedByteCount: Int,
            incomingByteCount: Int,
        )
        case unacceptableHTTPStatus(HTTPURLResponse)
    }

    private static let candidateMaximumResponseByteCount = 200 * 1_024 * 1_024

    public static var defaultMaximumResponseByteCount: Int {
        let physicalMemoryLimit = ProcessInfo.processInfo.physicalMemory / 10
        let intLimit = UInt64(Int.max)
        let boundedPhysicalMemoryLimit = min(physicalMemoryLimit, intLimit)
        return max(
            1,
            min(candidateMaximumResponseByteCount, Int(boundedPhysicalMemoryLimit)),
        )
    }

    private let transport: IrisSessionTransport

    public init() {
        transport = IrisSessionTransport(
            configuration: Self.irisStatelessConfiguration(),
            maximumResponseByteCount: Self.defaultMaximumResponseByteCount,
        )
    }

    public init(maximumResponseByteCount: Int) throws {
        guard maximumResponseByteCount > 0 else {
            throw Error.invalidMaximumResponseByteCount(maximumResponseByteCount)
        }
        transport = IrisSessionTransport(
            configuration: Self.irisStatelessConfiguration(),
            maximumResponseByteCount: maximumResponseByteCount,
        )
    }

    init(transport: IrisSessionTransport) {
        self.transport = transport
    }

    public func request(for url: URL) async throws -> ImageNetworkRequest {
        var urlRequest = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
        )
        urlRequest.httpMethod = "GET"
        urlRequest.httpBody = nil

        let transport = transport
        let preparedRequest = urlRequest
        return ImageNetworkRequest(
            identity: ImageNetworkRequestIdentity(url),
        ) {
            try Self.validate(
                await transport.send(preparedRequest),
            )
        }
    }

    private static func validate(
        _ response: ImageNetworkResponse,
    ) throws -> ImageNetworkResponse {
        if let httpResponse = response.urlResponse as? HTTPURLResponse,
           !(200..<300).contains(httpResponse.statusCode)
        {
            throw Error.unacceptableHTTPStatus(httpResponse)
        }
        return response
    }

    static func irisStatelessConfiguration() -> URLSessionConfiguration {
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
}
