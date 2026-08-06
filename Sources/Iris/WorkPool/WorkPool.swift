//
//  WorkPool.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

import Foundation

/// Coordinates one in-flight operation for each key and gives every consumer
/// an independently cancellable subscription to its terminal result.
internal actor WorkPool<Key: Hashable & Sendable, Output: Sendable> {
    private typealias ConsumerId = UInt64
    private typealias Continuation = AsyncThrowingStream<Output, any Error>.Continuation

    private final class EntryToken: Sendable {}

    private struct Entry {
        let token: EntryToken
        let underlyingTask: Task<Void, Never>
        var consumers: [ConsumerId: Continuation]
    }

    private var entries: [Key: Entry] = [:]
    private var nextConsumerId: ConsumerId = 0
    private nonisolated let onFinishAttemptCompleted: (@Sendable () async -> Void)?

    internal init(
        onFinishAttemptCompleted: (@Sendable () async -> Void)? = nil
    ) {
        self.onFinishAttemptCompleted = onFinishAttemptCompleted
    }

    /// Subscribes one consumer to the work identified by `key`.
    ///
    /// `operation` is used only when this call creates a new entry. A call that
    /// joins existing work never replaces the operation already in flight.
    internal func subscribe(
        to key: Key,
        priority: TaskPriority? = nil,
        operation: @escaping @Sendable () async throws -> Output
    ) -> WorkSubscription<Output> {
        let consumerId = allocateConsumerId()
        let pair = AsyncThrowingStream<Output, any Error>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )

        if var entry = entries[key] {
            entry.consumers[consumerId] = pair.continuation
            entries[key] = entry

            return subscription(
                stream: pair.stream,
                continuation: pair.continuation,
                key: key,
                token: entry.token,
                consumerId: consumerId
            )
        }

        let token = EntryToken()
        let launchPriority = priority ?? Task.currentPriority
        let underlyingTask = Task(priority: launchPriority) { [weak self] in
            let result = await Self.run(operation: operation)
            guard let self else { return }

            await self.finish(key: key, token: token, result: result)
            if let onFinishAttemptCompleted = self.onFinishAttemptCompleted {
                await onFinishAttemptCompleted()
            }
        }

        entries[key] = Entry(
            token: token,
            underlyingTask: underlyingTask,
            consumers: [consumerId: pair.continuation]
        )

        return subscription(
            stream: pair.stream,
            continuation: pair.continuation,
            key: key,
            token: token,
            consumerId: consumerId
        )
    }

    private func subscription(
        stream: AsyncThrowingStream<Output, any Error>,
        continuation: Continuation,
        key: Key,
        token: EntryToken,
        consumerId: ConsumerId
    ) -> WorkSubscription<Output> {
        continuation.onTermination = { @Sendable [weak self] _ in
            Task {
                await self?.unsubscribe(
                    key: key,
                    token: token,
                    consumerId: consumerId
                )
            }
        }

        return WorkSubscription(stream: stream) { [self] in
            await unsubscribe(
                key: key,
                token: token,
                consumerId: consumerId
            )
        }
    }

    private func finish(
        key: Key,
        token: EntryToken,
        result: Result<Output, any Error>
    ) {
        guard let entry = entries[key], entry.token === token else {
            return
        }

        entries.removeValue(forKey: key)

        for continuation in entry.consumers.values {
            switch result {
            case let .success(output):
                continuation.yield(output)
                continuation.finish()
            case let .failure(error):
                continuation.finish(throwing: error)
            }
        }
    }

    private func unsubscribe(
        key: Key,
        token: EntryToken,
        consumerId: ConsumerId
    ) {
        guard var entry = entries[key], entry.token === token else {
            return
        }
        guard let continuation = entry.consumers.removeValue(forKey: consumerId) else {
            return
        }

        let shouldCancelUnderlyingTask = entry.consumers.isEmpty
        if shouldCancelUnderlyingTask {
            entries.removeValue(forKey: key)
        } else {
            entries[key] = entry
        }

        continuation.finish(throwing: CancellationError())

        if shouldCancelUnderlyingTask {
            entry.underlyingTask.cancel()
        }
    }

    private func allocateConsumerId() -> ConsumerId {
        defer { nextConsumerId &+= 1 }
        return nextConsumerId
    }

    @concurrent
    private static func run(
        operation: @escaping @Sendable () async throws -> Output
    ) async -> Result<Output, any Error> {
        do {
            return .success(try await operation())
        } catch {
            return .failure(error)
        }
    }
}
