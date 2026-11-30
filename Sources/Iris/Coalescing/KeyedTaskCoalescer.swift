//
//  KeyedTaskCoalescer.swift
//  Iris
//
//  Created by weixi on 2026/9/28.
//  Copyright © 2026 Iris. All rights reserved.
//

/// Shares an in-flight operation for each key while allowing callers to cancel independently.
internal actor KeyedTaskCoalescer<Key: Hashable & Sendable, Output: Sendable> {
    private typealias Stream = AsyncThrowingStream<Output, any Error>

    /// Its identity distinguishes this execution from later work for the same key.
    private final class Execution {
        var task: Task<Void, Never>?
        var waiters: [ObjectIdentifier: Stream.Continuation] = [:]
    }

    private final class Waiter {
        let stream: Stream
        let continuation: Stream.Continuation

        init() {
            let pair = Stream.makeStream(bufferingPolicy: .bufferingNewest(1))
            stream = pair.stream
            continuation = pair.continuation
        }
    }

    private var executions: [Key: Execution] = [:]

    // Deterministic checkpoints for cancellation and replacement tests.
    private let onWaiterRegistered: (@Sendable () async -> Void)?
    private let onExecutionFinished: (@Sendable () async -> Void)?

    internal init(
        onWaiterRegistered: (@Sendable () async -> Void)? = nil,
        onExecutionFinished: (@Sendable () async -> Void)? = nil,
    ) {
        self.onWaiterRegistered = onWaiterRegistered
        self.onExecutionFinished = onExecutionFinished
    }

    /// Joins the current execution for `key`, or starts `operation` if none exists.
    ///
    /// Only the first caller's operation and launch priority are used. Cancelling
    /// a caller ends its wait; the last caller to leave cancels the shared task.
    /// Completed executions are removed before delivery, so later calls start fresh work.
    internal func run(
        key: Key,
        priority: TaskPriority? = nil,
        operation: @escaping @Sendable () async throws -> Output,
    ) async throws -> Output {
        try Task.checkCancellation()

        let execution = executions[key] ?? startExecution(
            key: key,
            priority: priority,
            operation: operation,
        )
        let waiter = Waiter()
        execution.waiters[ObjectIdentifier(waiter)] = waiter.continuation
        defer { leave(waiter, execution: execution, key: key) }

        if let onWaiterRegistered {
            await onWaiterRegistered()
        }

        let output: Output?
        do {
            var iterator = waiter.stream.makeAsyncIterator()
            output = try await iterator.next()
        } catch {
            try Task.checkCancellation()
            throw error
        }

        // This is the delivery point, including when a result was buffered.
        try Task.checkCancellation()
        guard let output else {
            // Only cancellation can end this private stream without a result.
            throw CancellationError()
        }
        return output
    }

    private func startExecution(
        key: Key,
        priority: TaskPriority?,
        operation: @escaping @Sendable () async throws -> Output,
    ) -> Execution {
        let execution = Execution()
        execution.task = Task(priority: priority ?? Task.currentPriority) {
            let result = await Self.perform(operation)
            self.finish(execution, key: key, result: result)
            if let onExecutionFinished = self.onExecutionFinished {
                await onExecutionFinished()
            }
        }
        executions[key] = execution
        return execution
    }

    private func leave(_ waiter: Waiter, execution: Execution, key: Key) {
        execution.waiters.removeValue(forKey: ObjectIdentifier(waiter))
        guard execution.waiters.isEmpty, executions[key] === execution else { return }

        executions.removeValue(forKey: key)
        execution.task?.cancel()
    }

    private func finish(_ execution: Execution, key: Key, result: Result<Output, any Error>) {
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

    @concurrent
    private static func perform(
        _ operation: @escaping @Sendable () async throws -> Output,
    ) async -> Result<Output, any Error> {
        do {
            return .success(try await operation())
        } catch {
            return .failure(error)
        }
    }
}
