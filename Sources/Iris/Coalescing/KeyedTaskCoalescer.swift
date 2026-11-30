//
//  KeyedTaskCoalescer.swift
//  Iris
//
//  Created by weixi on 2026/9/28.
//  Copyright © 2026 Iris. All rights reserved.
//

/// Shares an in-flight operation for each key while allowing callers to cancel independently.
internal actor KeyedTaskCoalescer<Key: Hashable & Sendable, Output: Sendable> {
    private let tasks = InFlightTasks<Key, Output>()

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

        let waiter = tasks.join(key) { execution in
            Task(priority: priority ?? Task.currentPriority) {
                let result = await Self.perform(operation)
                tasks.finish(execution, for: key, with: result)
                if let onExecutionFinished {
                    await onExecutionFinished()
                }
            }
        }
        defer { tasks.leave(waiter, for: key) }
        if let onWaiterRegistered {
            await onWaiterRegistered()
        }
        return try await waiter.value(isolation: self)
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
