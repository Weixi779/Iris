//
//  NetworkError.swift
//  Iris
//
//  Created by weixi on 2026/10/2.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

/// A configuration or response failure produced by `URLSessionClient`.
///
/// URLSession errors pass through unchanged. Caller cancellation is reported
/// as `CancellationError`.
public enum NetworkError: Error, Sendable {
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
