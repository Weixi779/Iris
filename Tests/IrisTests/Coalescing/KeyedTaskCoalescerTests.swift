//
//  KeyedTaskCoalescerTests.swift
//  IrisTests
//
//  Created by weixi on 2026/9/28.
//  Copyright © 2026 Iris. All rights reserved.
//

import Dispatch
import Foundation
import Testing
@testable import Iris

@Suite("KeyedTaskCoalescer", .timeLimit(.minutes(1)))
struct KeyedTaskCoalescerTests {
    @Test("Overlapping callers share the first operation's result", arguments: [false, true])
    func sameKeySharesOneOperation(fails: Bool) async throws {
        let registrations = AsyncStream<Void>.makeStream()
        var registered = registrations.stream.makeAsyncIterator()
        let coalescer = KeyedTaskCoalescer<String, Int>(
            onWaiterRegistered: { registrations.continuation.yield(()) },
        )
        let release = CoalescerTestGate()
        let operationCount = CoalescerTestCounter()
        let first = Task {
            try await coalescer.run(key: "image") {
                await operationCount.increment()
                await release.wait()
                if fails { throw CoalescerTestFailure.expected }
                return 42
            }
        }
        await registered.next()
        let second = Task {
            try await coalescer.run(key: "image") {
                Issue.record("Joining must not replace the original operation")
                return 99
            }
        }
        await registered.next()
        await release.open()

        if fails {
            await #expect(throws: CoalescerTestFailure.self) { try await first.value }
            await #expect(throws: CoalescerTestFailure.self) { try await second.value }
        } else {
            #expect(try await first.value == 42)
            #expect(try await second.value == 42)
        }
        #expect(await operationCount.value == 1)
    }

    @Test("Operations for different keys can run concurrently")
    func differentKeysRunConcurrently() async throws {
        let coalescer = KeyedTaskCoalescer<String, String>()
        let firstStarted = CoalescerTestGate()
        let secondStarted = CoalescerTestGate()
        let release = CoalescerTestGate()
        let first = Task {
            try await coalescer.run(key: "first") {
                await firstStarted.open()
                await release.wait()
                return "first"
            }
        }
        let second = Task {
            try await coalescer.run(key: "second") {
                await secondStarted.open()
                await release.wait()
                return "second"
            }
        }

        await firstStarted.wait()
        await secondStarted.wait()
        await release.open()
        #expect(try await first.value == "first")
        #expect(try await second.value == "second")
    }

    @Test("Cancelling either caller preserves the other caller's work", arguments: [false, true])
    func callerCancellationIsIndependent(cancelFirst: Bool) async throws {
        let registrations = AsyncStream<Void>.makeStream()
        var registered = registrations.stream.makeAsyncIterator()
        let coalescer = KeyedTaskCoalescer<String, Int>(
            onWaiterRegistered: { registrations.continuation.yield(()) },
        )
        let release = CoalescerTestGate()
        let first = Task {
            try await coalescer.run(key: "image") {
                await release.wait()
                try Task.checkCancellation()
                return 7
            }
        }
        await registered.next()
        let second = Task {
            try await coalescer.run(key: "image") {
                Issue.record("Joining must not replace the original operation")
                return -1
            }
        }
        await registered.next()

        let cancelled = cancelFirst ? first : second
        let remaining = cancelFirst ? second : first
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }

        await release.open()
        #expect(try await remaining.value == 7)
    }

    @Test("The last caller cancels the producer and leaves before run throws")
    func lastCallerCancellationCleansUpBeforeReturning() async throws {
        let coalescer = KeyedTaskCoalescer<String, Int>()
        let started = CoalescerTestGate()
        let cancellationObserved = CoalescerTestGate()
        let oldRelease = CoalescerTestUncancellableGate()
        let first = Task {
            try await coalescer.run(key: "image") {
                await started.open()
                return await withTaskCancellationHandler {
                    await oldRelease.wait()
                    return 1
                } onCancel: {
                    Task { await cancellationObserved.open() }
                }
            }
        }
        await started.wait()
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        await cancellationObserved.wait()

        // The cancelled producer is still alive. A new call must start fresh.
        #expect(try await coalescer.run(key: "image") { 2 } == 2)
        await oldRelease.open()
    }

    @Test("An already cancelled caller does not start an operation")
    func cancelledCallerDoesNotStartWork() async throws {
        let coalescer = KeyedTaskCoalescer<String, Int>()
        let enter = CoalescerTestUncancellableGate()
        let caller = Task {
            await enter.wait()
            return try await coalescer.run(key: "image") {
                Issue.record("A cancelled caller must not start work")
                return 1
            }
        }
        caller.cancel()
        await enter.open()
        await #expect(throws: CancellationError.self) { try await caller.value }
        #expect(try await coalescer.run(key: "image") { 2 } == 2)
    }

    @Test("Cancellation wins over a buffered success or failure", arguments: [false, true])
    func cancellationWinsOverBufferedResult(fails: Bool) async {
        let registered = CoalescerTestGate()
        let beginWaiting = CoalescerTestUncancellableGate()
        let finished = CoalescerTestGate()
        let coalescer = KeyedTaskCoalescer<String, Int>(
            onWaiterRegistered: {
                await registered.open()
                await beginWaiting.wait()
            },
            onExecutionFinished: { await finished.open() },
        )
        let caller = Task {
            try await coalescer.run(key: "image") {
                if fails { throw CoalescerTestFailure.expected }
                return 21
            }
        }
        await registered.wait()
        await finished.wait()
        caller.cancel()
        await beginWaiting.open()
        await #expect(throws: CancellationError.self) { try await caller.value }
    }

    // There is no suspension between run's final cancellation check and delivery.
    // These tests cover cancellation after the caller has observed that delivery.
    @Test("Cancellation after run returns preserves its success")
    func cancellationAfterReturnPreservesSuccess() async throws {
        let coalescer = KeyedTaskCoalescer<String, Int>()
        let returned = CoalescerTestGate()
        let finishCaller = CoalescerTestUncancellableGate()
        let caller = Task {
            let output = try await coalescer.run(key: "image") { 34 }
            await returned.open()
            await finishCaller.wait()
            return output
        }
        await returned.wait()
        caller.cancel()
        await finishCaller.open()
        #expect(try await caller.value == 34)
    }

    @Test("Cancellation after run throws preserves its failure")
    func cancellationAfterReturnPreservesFailure() async {
        let coalescer = KeyedTaskCoalescer<String, Int>()
        let returned = CoalescerTestGate()
        let finishCaller = CoalescerTestUncancellableGate()
        let caller = Task {
            do {
                _ = try await coalescer.run(key: "image") {
                    throw CoalescerTestFailure.expected
                }
                Issue.record("Expected the operation's failure")
                return false
            } catch CoalescerTestFailure.expected {
                await returned.open()
                await finishCaller.wait()
                return true
            } catch {
                Issue.record("Unexpected error: \(error)")
                await returned.open()
                return false
            }
        }
        await returned.wait()
        caller.cancel()
        await finishCaller.open()
        #expect(await caller.value)
    }

    @Test("A retired execution cannot finish a replacement for the same key")
    func retiredExecutionCannotFinishReplacement() async throws {
        let registrations = AsyncStream<Void>.makeStream()
        var registered = registrations.stream.makeAsyncIterator()
        let oldFinished = CoalescerTestGate()
        let coalescer = KeyedTaskCoalescer<String, Int>(
            onWaiterRegistered: { registrations.continuation.yield(()) },
            onExecutionFinished: { await oldFinished.open() },
        )
        let oldStarted = CoalescerTestGate()
        let oldRelease = CoalescerTestUncancellableGate()
        let newRelease = CoalescerTestGate()
        let old = Task {
            try await coalescer.run(key: "image") {
                await oldStarted.open()
                await oldRelease.wait()
                return 1
            }
        }
        await registered.next()
        await oldStarted.wait()
        old.cancel()
        await #expect(throws: CancellationError.self) { try await old.value }

        let replacement = Task {
            try await coalescer.run(key: "image") {
                await newRelease.wait()
                return 2
            }
        }
        await registered.next()
        await oldRelease.open()
        // The replacement remains blocked; this can only be the old completion.
        await oldFinished.wait()
        let joined = Task {
            try await coalescer.run(key: "image") {
                Issue.record("The old completion removed the replacement")
                return 3
            }
        }
        await registered.next()
        await newRelease.open()
        #expect(try await replacement.value == 2)
        #expect(try await joined.value == 2)
    }

    @Test("Immediate success and failure both allow a fresh execution", arguments: [false, true])
    func terminalResultsAreNotCached(fails: Bool) async throws {
        let coalescer = KeyedTaskCoalescer<Int, Int>()
        if fails {
            await #expect(throws: CoalescerTestFailure.self) {
                try await coalescer.run(key: 1) { throw CoalescerTestFailure.expected }
            }
        } else {
            #expect(try await coalescer.run(key: 1) { 55 } == 55)
        }
        #expect(try await coalescer.run(key: 1) { 89 } == 89)
    }

    @Test("The first caller chooses launch priority")
    func firstCallerChoosesLaunchPriority() async throws {
        let registrations = AsyncStream<Void>.makeStream()
        var registered = registrations.stream.makeAsyncIterator()
        let coalescer = KeyedTaskCoalescer<String, TaskPriority>(
            onWaiterRegistered: { registrations.continuation.yield(()) },
        )
        let release = CoalescerTestGate()
        let first = Task {
            try await coalescer.run(key: "image", priority: .high) {
                await release.wait()
                return Task.currentPriority
            }
        }
        await registered.next()
        let second = Task {
            try await coalescer.run(key: "image", priority: .background) {
                Issue.record("Joining must not replace the original operation")
                return Task.currentPriority
            }
        }
        await registered.next()
        await release.open()
        #expect(try await first.value == .high)
        #expect(try await second.value == .high)
    }

    @Test("Caller operation runs outside the coalescer actor")
    func operationRunsOutsideCoalescerActor() async throws {
        let registrations = AsyncStream<Void>.makeStream()
        var registered = registrations.stream.makeAsyncIterator()
        let coalescer = KeyedTaskCoalescer<String, Int>(
            onWaiterRegistered: { registrations.continuation.yield(()) },
        )
        let probe = CoalescerSynchronousProbe()
        defer { probe.releaseAndUnblockObservers() }
        let first = Task {
            try await coalescer.run(key: "first") {
                probe.blockUntilReleased()
                return 1
            }
        }
        await registered.next()
        await probe.waitUntilBlocked()
        let second = Task {
            try await coalescer.run(key: "second") { 2 }
        }
        // A cancelled stream wait lets the defer unblock the producer if the
        // suite time limit detects that it is occupying the coalescer actor.
        await registered.next()
        try Task.checkCancellation()
        probe.releaseAndUnblockObservers()
        #expect(try await first.value == 1)
        #expect(try await second.value == 2)
    }
}

private enum CoalescerTestFailure: Error {
    case expected
}

private actor CoalescerTestCounter {
    private(set) var value = 0

    func increment() {
        value += 1
    }
}

private actor CoalescerTestGate {
    private var isOpen = false
    private var nextWaiterId: UInt64 = 0
    private var waiters: [UInt64: CheckedContinuation<Void, Never>] = [:]

    func wait() async {
        guard !isOpen, !Task.isCancelled else { return }

        let waiterId = nextWaiterId
        nextWaiterId &+= 1

        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !isOpen, !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                waiters[waiterId] = continuation
            }
        } onCancel: {
            Task { await self.cancelWaiter(waiterId) }
        }
    }

    func open() {
        guard !isOpen else { return }
        isOpen = true

        let continuations = waiters.values
        waiters.removeAll(keepingCapacity: false)
        for continuation in continuations {
            continuation.resume()
        }
    }

    private func cancelWaiter(_ waiterId: UInt64) {
        waiters.removeValue(forKey: waiterId)?.resume()
    }
}

/// Used only when cancellation itself is the input under test and the
/// cancelled task must intentionally reach a later checkpoint.
private actor CoalescerTestUncancellableGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }

        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        guard !isOpen else { return }
        isOpen = true

        let continuations = waiters
        waiters.removeAll(keepingCapacity: false)
        for continuation in continuations {
            continuation.resume()
        }
    }
}

private final class CoalescerSynchronousProbe: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private var isBlocked = false
    private var blockedContinuation: CheckedContinuation<Void, Never>?

    func blockUntilReleased() {
        lock.lock()
        isBlocked = true
        let continuation = blockedContinuation
        blockedContinuation = nil
        lock.unlock()
        continuation?.resume()
        release.wait()
    }

    func waitUntilBlocked() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isBlocked {
                lock.unlock()
                continuation.resume()
            } else {
                blockedContinuation = continuation
                lock.unlock()
            }
        }
    }

    func releaseAndUnblockObservers() {
        lock.lock()
        isBlocked = true
        let continuation = blockedContinuation
        blockedContinuation = nil
        lock.unlock()
        continuation?.resume()
        release.signal()
    }
}
