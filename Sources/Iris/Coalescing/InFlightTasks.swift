//
//  InFlightTasks.swift
//  Iris
//
//  Created by weixi on 2026/11/30.
//  Copyright © 2026 Iris. All rights reserved.
//

/// Synchronous registration and retirement inside the owning actor's isolation.
/// Only the individual waiter's stream crosses that boundary.
final class InFlightTasks<Key: Hashable, Output: Sendable> {
    typealias Waiter = TaskWaiters<Output>.Waiter

    final class Execution {
        fileprivate var task: Task<Void, Never>?
        fileprivate var waiters = TaskWaiters<Output>()
    }

    private var executions: [Key: Execution] = [:]
    var isEmpty: Bool { executions.isEmpty }

    func join(_ key: Key, start: (Execution) -> Task<Void, Never>) -> Waiter {
        let execution: Execution
        if let current = executions[key] {
            execution = current
        } else {
            execution = Execution()
            executions[key] = execution
            execution.task = start(execution)
        }
        return execution.waiters.join()
    }

    func leave(_ waiter: Waiter, for key: Key) {
        guard let execution = executions[key],
              execution.waiters.leave(waiter),
              execution.waiters.isEmpty else { return }
        executions.removeValue(forKey: key)
        execution.task?.cancel()
    }

    func finish(_ execution: Execution, for key: Key, with result: Result<Output, any Error>) {
        guard executions[key] === execution else { return }
        executions.removeValue(forKey: key)
        execution.waiters.finish(with: result)
    }
}

/// One terminal result, with an independently cancellable wait for each caller.
struct TaskWaiters<Output: Sendable> {
    typealias Stream = AsyncThrowingStream<Output, any Error>

    final class Waiter: Sendable {
        private let stream: Stream
        fileprivate let continuation: Stream.Continuation

        fileprivate init() {
            (stream, continuation) = Stream.makeStream(bufferingPolicy: .bufferingNewest(1))
        }

        func value(isolation: isolated any Actor) async throws -> Output {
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
        }
    }

    private var continuations: [ObjectIdentifier: Stream.Continuation] = [:]
    var isEmpty: Bool { continuations.isEmpty }

    mutating func join() -> Waiter {
        let waiter = Waiter()
        continuations[ObjectIdentifier(waiter)] = waiter.continuation
        return waiter
    }

    @discardableResult
    mutating func leave(_ waiter: Waiter) -> Bool {
        continuations.removeValue(forKey: ObjectIdentifier(waiter)) != nil
    }

    mutating func finish(with result: Result<Output, any Error>) {
        for continuation in continuations.values {
            switch result {
            case let .success(output):
                continuation.yield(output)
                continuation.finish()
            case let .failure(error):
                continuation.finish(throwing: error)
            }
        }
        continuations.removeAll()
    }
}
