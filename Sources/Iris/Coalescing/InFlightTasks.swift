//
//  InFlightTasks.swift
//  Iris
//
//  Created by weixi on 2026/11/30.
//  Copyright © 2026 Iris. All rights reserved.
//

import Synchronization

/// Synchronous registration and retirement inside the owning actor's isolation.
/// Only the individual waiter's stream crosses that boundary.
package final class InFlightTasks<Key: Hashable, Output: Sendable> {
    package typealias Waiter = TaskWaiters<Output>.Waiter

    package final class Execution {
        fileprivate var task: Task<Void, Never>?
        fileprivate var waiters = TaskWaiters<Output>()
    }

    private var executions: [Key: Execution] = [:]
    var isEmpty: Bool { executions.isEmpty }

    package init() {}

    package func join(_ key: Key, start: (Execution) -> Task<Void, Never>) -> Waiter {
        let execution: Execution
        if let current = executions[key], current.waiters.hasActiveWaiters {
            execution = current
        } else {
            executions.removeValue(forKey: key)?.task?.cancel()
            execution = Execution()
            executions[key] = execution
            execution.task = start(execution)
        }
        return execution.waiters.join()
    }

    package func leave(_ waiter: Waiter, for key: Key) {
        guard let execution = executions[key],
              execution.waiters.leave(waiter),
              !execution.waiters.hasActiveWaiters else { return }
        executions.removeValue(forKey: key)
        execution.task?.cancel()
    }

    package func cancelAll() {
        let retired = executions.values
        executions.removeAll()
        for execution in retired {
            execution.task?.cancel()
            execution.waiters.finish(with: .failure(CancellationError()))
        }
    }

    /// Returns whether the registered execution still had a waiter for its result.
    @discardableResult
    package func finish(_ execution: Execution, for key: Key, with result: Result<Output, any Error>) -> Bool {
        guard executions[key] === execution else { return false }
        executions.removeValue(forKey: key)
        let hasWaiters = execution.waiters.hasActiveWaiters
        execution.waiters.finish(with: result)
        return hasWaiters
    }
}

/// One terminal result, with an independently cancellable wait for each caller.
package struct TaskWaiters<Output: Sendable> {
    typealias Stream = AsyncThrowingStream<Output, any Error>

    package final class Waiter: Sendable {
        private let stream: Stream
        fileprivate let continuation: Stream.Continuation
        // A replacement can reach the owner before the cancelled task runs its defer.
        private let cancelled = Mutex(false)

        fileprivate var isCancelled: Bool { cancelled.withLock { $0 } }

        fileprivate init() {
            (stream, continuation) = Stream.makeStream(bufferingPolicy: .bufferingNewest(1))
        }

        package func value(isolation: isolated any Actor) async throws -> Output {
            try await withTaskCancellationHandler {
                var iterator = stream.makeAsyncIterator()
                let output: Output?
                do {
                    output = try await iterator.next()
                } catch {
                    try Task.checkCancellation()
                    throw error
                }
                try Task.checkCancellation()
                guard let output else { throw CancellationError() }
                return output
            } onCancel: {
                cancelled.withLock { $0 = true }
            }
        }
    }

    private var waiters: [ObjectIdentifier: Waiter] = [:]
    fileprivate var hasActiveWaiters: Bool { waiters.values.contains { !$0.isCancelled } }

    mutating func join() -> Waiter {
        let waiter = Waiter()
        waiters[ObjectIdentifier(waiter)] = waiter
        return waiter
    }

    @discardableResult
    mutating func leave(_ waiter: Waiter) -> Bool {
        waiters.removeValue(forKey: ObjectIdentifier(waiter)) != nil
    }

    mutating func finish(with result: Result<Output, any Error>) {
        for waiter in waiters.values {
            let continuation = waiter.continuation
            switch result {
            case let .success(output):
                continuation.yield(output)
                continuation.finish()
            case let .failure(error):
                continuation.finish(throwing: error)
            }
        }
        waiters.removeAll()
    }
}
