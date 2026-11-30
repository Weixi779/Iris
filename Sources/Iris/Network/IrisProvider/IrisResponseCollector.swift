//
//  IrisResponseCollector.swift
//  Iris
//
//  Created by weixi on 2026/8/3.
//

import Foundation

/// Collects one data task's response without introducing session-wide routing state.
///
/// URLSession delivers this task-specific delegate's callbacks on the session's
/// serial delegate queue. The continuation is installed before the task resumes;
/// every mutable property below is subsequently confined to that callback queue.
final class IrisResponseCollector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    typealias Continuation = CheckedContinuation<ImageNetworkResponse, any Error>

    private let maximumResponseByteCount: Int

    private var data = Data()
    private var response: URLResponse?
    private var terminalError: (any Error)?
    private var continuation: Continuation?

    init(maximumResponseByteCount: Int) {
        self.maximumResponseByteCount = maximumResponseByteCount
    }

    func response(for task: URLSessionDataTask) async throws -> ImageNetworkResponse {
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    self.continuation = continuation
                    task.resume()
                }
            } onCancel: {
                task.cancel()
            }
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            throw error
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void,
    ) {
        self.response = response

        guard
            let error = IrisSessionTransport.admissionError(
                expectedContentLength: response.expectedContentLength,
                maximumResponseByteCount: maximumResponseByteCount,
            )
        else {
            completionHandler(.allow)
            return
        }

        terminalError = error
        completionHandler(.cancel)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive incomingData: Data,
    ) {
        guard terminalError == nil else { return }

        let remainingByteCount = maximumResponseByteCount - data.count
        guard incomingData.count <= remainingByteCount else {
            terminalError = IrisNetworkProvider.Error.accumulatedBytesExceedLimit(
                maximumResponseByteCount: maximumResponseByteCount,
                receivedByteCount: data.count,
                incomingByteCount: incomingData.count,
            )
            dataTask.cancel()
            return
        }

        data.append(incomingData)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: (any Error)?,
    ) {
        let result: Result<ImageNetworkResponse, any Error>
        if let terminalError {
            result = .failure(terminalError)
        } else if let error {
            result = .failure(error)
        } else if let response {
            result = .success(ImageNetworkResponse(data: data, urlResponse: response))
        } else {
            result = .failure(IrisNetworkProvider.Error.missingResponse)
        }

        data.removeAll(keepingCapacity: false)
        let continuation = continuation
        self.continuation = nil
        continuation?.resume(with: result)
    }
}
