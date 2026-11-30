//
//  ResponseCollector.swift
//  Iris
//
//  Created by weixi on 2026/8/3.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

/// Collects one data task's response without introducing session-wide routing state.
///
/// URLSession delivers this task-specific delegate's callbacks on the session's
/// serial delegate queue. All mutable state is confined to that queue after
/// the collector is installed, before the task resumes.
final class ResponseCollector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    typealias Completion = @Sendable (Result<NetworkResponse, any Error>) -> Void

    private let byteLimit: Int
    private var data = Data()
    private var response: URLResponse?
    private var failure: NetworkError?
    private var completion: Completion?

    init(byteLimit: Int, completion: @escaping Completion) {
        self.byteLimit = byteLimit
        self.completion = completion
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void,
    ) {
        self.response = response

        guard response.expectedContentLength > Int64(byteLimit) else {
            completionHandler(.allow)
            return
        }

        failure = .declaredContentLengthExceedsLimit(
            maximumResponseByteCount: byteLimit,
            declaredContentLength: response.expectedContentLength,
        )
        completionHandler(.cancel)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive chunk: Data,
    ) {
        guard failure == nil else { return }

        guard chunk.count <= byteLimit - data.count else {
            failure = .accumulatedBytesExceedLimit(
                maximumResponseByteCount: byteLimit,
                receivedByteCount: data.count,
                incomingByteCount: chunk.count,
            )
            dataTask.cancel()
            return
        }

        data.append(chunk)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: (any Error)?,
    ) {
        guard let completion else { return }

        let result: Result<NetworkResponse, any Error>
        if let failure {
            result = .failure(failure)
        } else if let error {
            result = .failure(error)
        } else if let response {
            result = .success(NetworkResponse(data: data, urlResponse: response))
        } else {
            result = .failure(NetworkError.missingResponse)
        }

        self.completion = nil
        data.removeAll(keepingCapacity: false)
        response = nil
        failure = nil
        completion(result)
    }
}
