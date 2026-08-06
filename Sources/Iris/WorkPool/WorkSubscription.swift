//
//  WorkSubscription.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

import Foundation

internal enum WorkSubscriptionError: Error, Equatable, Sendable {
    case finishedWithoutValue
}

/// A single-consume handle for one consumer of shared work.
internal struct WorkSubscription<Output: Sendable>: ~Copyable, Sendable {
    private let stream: AsyncThrowingStream<Output, any Error>
    private let unsubscribe: @Sendable () async -> Void

    internal init(
        stream: AsyncThrowingStream<Output, any Error>,
        unsubscribe: @escaping @Sendable () async -> Void
    ) {
        self.stream = stream
        self.unsubscribe = unsubscribe
    }

    deinit {
        let unsubscribe = unsubscribe
        Task {
            await unsubscribe()
        }
    }

    internal consuming func cancel() async {
        await unsubscribe()
    }

    internal consuming func value() async throws -> Output {
        let stream = stream
        let unsubscribe = unsubscribe

        return try await withTaskCancellationHandler {
            do {
                var iterator = stream.makeAsyncIterator()
                let output = try await iterator.next()

                if Task.isCancelled {
                    await unsubscribe()
                    throw CancellationError()
                }

                guard let output else {
                    throw WorkSubscriptionError.finishedWithoutValue
                }
                return output
            } catch {
                if Task.isCancelled {
                    await unsubscribe()
                    throw CancellationError()
                }
                throw error
            }
        } onCancel: {
            Task {
                await unsubscribe()
            }
        }
    }
}
