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
    typealias Stream = AsyncThrowingStream<Output, any Error>

    final class Execution {
        fileprivate var task: Task<Void, Never>?
        fileprivate var waiters: [ObjectIdentifier: Stream.Continuation] = [:]
    }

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
        let waiter = Waiter()
        execution.waiters[ObjectIdentifier(waiter)] = waiter.continuation
        return waiter
    }

    func leave(_ waiter: Waiter, for key: Key) {
        guard let execution = executions[key],
              execution.waiters.removeValue(forKey: ObjectIdentifier(waiter)) != nil,
              execution.waiters.isEmpty else { return }
        executions.removeValue(forKey: key)
        execution.task?.cancel()
    }

    func finish(_ execution: Execution, for key: Key, with result: Result<Output, any Error>) {
        guard executions[key] === execution else { return }
        executions.removeValue(forKey: key)
        for continuation in execution.waiters.values {
            switch result {
            case let .success(output):
                continuation.yield(output)
                continuation.finish()
            case let .failure(error):
                continuation.finish(throwing: error)
            }
        }
        execution.waiters.removeAll()
    }
}
