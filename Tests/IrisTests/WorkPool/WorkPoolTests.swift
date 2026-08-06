//
//  WorkPoolTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/2.
//

import Dispatch
import Foundation
import Testing
@testable import Iris

@Suite("WorkPool", .timeLimit(.minutes(1)))
struct WorkPoolTests {
    @Test("Consumers with the same key share one operation")
    func sameKeySharesOneOperation() async throws {
        let pool = WorkPool<String, Int>()
        let started = WorkPoolTestGate()
        let release = WorkPoolTestGate()
        let operationCount = WorkPoolTestCounter()
        let firstSubscribed = WorkPoolTestGate()
        let secondSubscribed = WorkPoolTestGate()

        let firstValue = Task {
            let subscription = await pool.subscribe(to: "image") {
                await operationCount.increment()
                await started.open()
                await release.wait()
                return 42
            }
            await firstSubscribed.open()
            return try await subscription.value()
        }
        await firstSubscribed.wait()

        let secondValue = Task {
            let subscription = await pool.subscribe(to: "image") {
                await operationCount.increment()
                return 99
            }
            await secondSubscribed.open()
            return try await subscription.value()
        }

        await secondSubscribed.wait()
        await started.wait()
        #expect(await operationCount.value == 1)

        await release.open()
        #expect(try await firstValue.value == 42)
        #expect(try await secondValue.value == 42)
        #expect(await operationCount.value == 1)
    }

    @Test("Operations for different keys can run concurrently")
    func differentKeysRunConcurrently() async throws {
        let pool = WorkPool<String, String>()
        let firstStarted = WorkPoolTestGate()
        let secondStarted = WorkPoolTestGate()
        let release = WorkPoolTestGate()
        let firstSubscribed = WorkPoolTestGate()
        let secondSubscribed = WorkPoolTestGate()

        let firstValue = Task {
            let subscription = await pool.subscribe(to: "first") {
                await firstStarted.open()
                await release.wait()
                return "first"
            }
            await firstSubscribed.open()
            return try await subscription.value()
        }
        let secondValue = Task {
            let subscription = await pool.subscribe(to: "second") {
                await secondStarted.open()
                await release.wait()
                return "second"
            }
            await secondSubscribed.open()
            return try await subscription.value()
        }

        await firstSubscribed.wait()
        await secondSubscribed.wait()
        await firstStarted.wait()
        await secondStarted.wait()
        await release.open()

        #expect(try await firstValue.value == "first")
        #expect(try await secondValue.value == "second")
    }

    @Test("Cancelling one consumer preserves shared work for the others")
    func oneConsumerCancellationIsIndependent() async throws {
        let pool = WorkPool<String, Int>()
        let started = WorkPoolTestGate()
        let release = WorkPoolTestGate()
        let secondSubscribed = WorkPoolTestGate()

        let first = await pool.subscribe(to: "image") {
            await started.open()
            await release.wait()
            try Task.checkCancellation()
            return 7
        }
        let secondValue = Task {
            let subscription = await pool.subscribe(to: "image") {
                Issue.record("A joined consumer must not replace the operation")
                return -1
            }
            await secondSubscribed.open()
            return try await subscription.value()
        }

        await started.wait()
        await secondSubscribed.wait()
        await first.cancel()
        await release.open()

        #expect(try await secondValue.value == 7)
    }

    @Test("Cancelling the last consumer cancels the underlying task")
    func lastConsumerCancellationCancelsUnderlyingTask() async throws {
        let pool = WorkPool<String, Int>()
        let started = WorkPoolTestGate()
        let release = WorkPoolTestGate()
        let cancellationObserved = WorkPoolTestGate()

        let subscription = await pool.subscribe(to: "image") {
            await started.open()
            return await withTaskCancellationHandler {
                await release.wait()
                return 1
            } onCancel: {
                Task { await cancellationObserved.open() }
            }
        }

        await started.wait()
        await subscription.cancel()
        await cancellationObserved.wait()
        await release.open()
    }

    @Test("Dropping a subscription unsubscribes its consumer")
    func droppingSubscriptionUnsubscribes() async {
        let pool = WorkPool<String, Int>()
        let started = WorkPoolTestGate()
        let release = WorkPoolTestGate()
        let cancellationObserved = WorkPoolTestGate()

        let subscription = await pool.subscribe(to: "image") {
            await started.open()
            return await withTaskCancellationHandler {
                await release.wait()
                return 1
            } onCancel: {
                Task { await cancellationObserved.open() }
            }
        }

        await started.wait()
        drop(subscription)
        await cancellationObserved.wait()
        await release.open()
    }

    @Test("Task cancellation removes the consumer before value returns")
    func waitingTaskCancellationRemovesConsumer() async throws {
        let pool = WorkPool<String, Int>()
        let oldStarted = WorkPoolTestGate()
        let oldRelease = WorkPoolTestGate()
        let oldCancellationObserved = WorkPoolTestGate()
        let newStarted = WorkPoolTestGate()
        let subscribed = WorkPoolTestGate()

        let value = Task {
            let subscription = await pool.subscribe(to: "image") {
                await oldStarted.open()
                return await withTaskCancellationHandler {
                    await oldRelease.wait()
                    return 1
                } onCancel: {
                    Task { await oldCancellationObserved.open() }
                }
            }
            await subscribed.open()
            return try await subscription.value()
        }

        await subscribed.wait()
        await oldStarted.wait()
        value.cancel()
        await expectCancellation(from: value)
        await oldCancellationObserved.wait()

        let replacement = await pool.subscribe(to: "image") {
            await newStarted.open()
            return 2
        }
        await newStarted.wait()
        #expect(try await replacement.value() == 2)

        await oldRelease.open()
    }

    @Test("Cancellation wins when a result is already buffered")
    func cancellationWinsOverBufferedResult() async throws {
        let pool = WorkPool<String, Int>()
        let release = WorkPoolTestGate()
        let invokeValue = WorkPoolTestGate()
        let subscribed = WorkPoolTestGate()
        let observerSubscribed = WorkPoolTestGate()

        let cancelledValue = Task {
            let subscription = await pool.subscribe(to: "image") {
                await release.wait()
                return 21
            }
            await subscribed.open()
            await invokeValue.wait()
            return try await subscription.value()
        }
        await subscribed.wait()

        let observerValue = Task {
            let subscription = await pool.subscribe(to: "image") {
                Issue.record("A joined consumer must not replace the operation")
                return -1
            }
            await observerSubscribed.open()
            return try await subscription.value()
        }

        await observerSubscribed.wait()
        await release.open()
        #expect(try await observerValue.value == 21)

        cancelledValue.cancel()
        await invokeValue.open()

        await expectCancellation(from: cancelledValue)
    }

    // `WorkSubscription.value()` deliberately has no suspension or injectable
    // callback between its final cancellation check and return/throw. Swift
    // therefore exposes no deterministic test seam inside that machine-level
    // window. These two tests cover the first externally observable boundary:
    // cancellation after `value()` has returned or thrown to its caller.
    @Test("Cancellation after value returns does not rewrite its success")
    func cancellationAfterValueReturnDoesNotRewriteSuccess() async throws {
        let pool = WorkPool<String, Int>()
        let valueReturned = WorkPoolTestGate()
        let allowTaskToReturn = WorkPoolTestGate()

        let task = Task {
            let subscription = await pool.subscribe(to: "image") { 34 }
            let output = try await subscription.value()
            await valueReturned.open()
            await allowTaskToReturn.wait()
            return output
        }

        await valueReturned.wait()
        task.cancel()
        await allowTaskToReturn.open()

        #expect(try await task.value == 34)
    }

    @Test("Cancellation after value returns does not rewrite its failure")
    func cancellationAfterValueReturnDoesNotRewriteFailure() async {
        let pool = WorkPool<String, Int>()
        let valueReturned = WorkPoolTestGate()
        let allowTaskToReturn = WorkPoolTestGate()

        let task = Task {
            let subscription = await pool.subscribe(to: "image") {
                throw WorkPoolTestFailure.expected
            }

            do {
                _ = try await subscription.value()
                return WorkPoolFailureObservation.unexpectedSuccess
            } catch WorkPoolTestFailure.expected {
                await valueReturned.open()
                await allowTaskToReturn.wait()
                return .expectedFailure
            } catch {
                return .unexpectedFailure
            }
        }

        await valueReturned.wait()
        task.cancel()
        await allowTaskToReturn.open()

        #expect(await task.value == .expectedFailure)
    }

    @Test("A stale entry token cannot finish a replacement operation")
    func staleEntryTokenCannotFinishReplacement() async throws {
        let oldFinishCompleted = WorkPoolTestGate()
        let pool = WorkPool<String, Int> {
            await oldFinishCompleted.open()
        }
        let oldStarted = WorkPoolTestGate()
        // This operation intentionally ignores cancellation so its stale
        // completion can race the replacement entry.
        let oldRelease = WorkPoolTestUncancellableGate()
        let newStarted = WorkPoolTestGate()
        let newRelease = WorkPoolTestGate()
        let replacementSubscribed = WorkPoolTestGate()
        let joinedSubscribed = WorkPoolTestGate()

        let old = await pool.subscribe(to: "image") {
            await oldStarted.open()
            await oldRelease.wait()
            return 1
        }
        await oldStarted.wait()
        await old.cancel()

        let replacementValue = Task {
            let subscription = await pool.subscribe(to: "image") {
                await newStarted.open()
                await newRelease.wait()
                return 2
            }
            await replacementSubscribed.open()
            return try await subscription.value()
        }

        await replacementSubscribed.wait()
        await newStarted.wait()
        await oldRelease.open()
        // The replacement is still blocked, so the first observed finish can
        // only be the stale entry's completed finish attempt.
        await oldFinishCompleted.wait()

        let joinedValue = Task {
            let subscription = await pool.subscribe(to: "image") {
                Issue.record("Stale completion removed the replacement entry")
                return 3
            }
            await joinedSubscribed.open()
            return try await subscription.value()
        }

        await joinedSubscribed.wait()
        await newRelease.open()
        #expect(try await replacementValue.value == 2)
        #expect(try await joinedValue.value == 2)
    }

    @Test("Success and failure both remove their entries")
    func terminalResultsRemoveEntries() async throws {
        let pool = WorkPool<String, Int>()

        let success = await pool.subscribe(to: "success") { 1 }
        #expect(try await success.value() == 1)

        let nextSuccess = await pool.subscribe(to: "success") { 2 }
        #expect(try await nextSuccess.value() == 2)

        let failure = await pool.subscribe(to: "failure") {
            throw WorkPoolTestFailure.expected
        }
        await expectFailure(from: failure)

        let recovered = await pool.subscribe(to: "failure") { 3 }
        #expect(try await recovered.value() == 3)
    }

    @Test("An operation may finish immediately after registration")
    func immediatelyFinishingOperationIsDelivered() async throws {
        let pool = WorkPool<Int, Int>()
        let subscription = await pool.subscribe(to: 1) { 55 }
        #expect(try await subscription.value() == 55)
    }

    @Test("The first consumer chooses launch priority")
    func firstConsumerChoosesLaunchPriority() async throws {
        let pool = WorkPool<String, TaskPriority>()
        let release = WorkPoolTestGate()
        let firstSubscribed = WorkPoolTestGate()
        let secondSubscribed = WorkPoolTestGate()

        let firstValue = Task {
            let subscription = await pool.subscribe(to: "image", priority: .high) {
                await release.wait()
                return Task.currentPriority
            }
            await firstSubscribed.open()
            return try await subscription.value()
        }
        await firstSubscribed.wait()

        let secondValue = Task {
            let subscription = await pool.subscribe(to: "image", priority: .background) {
                Task.currentPriority
            }
            await secondSubscribed.open()
            return try await subscription.value()
        }

        await secondSubscribed.wait()
        await release.open()
        #expect(try await firstValue.value == .high)
        #expect(try await secondValue.value == .high)
    }

    @Test("Caller operation does not execute on the WorkPool actor")
    func callerOperationRunsOutsideWorkPoolActor() async throws {
        let pool = WorkPool<String, Int>()
        let probe = WorkPoolSynchronousProbe()
        let firstSubscribed = WorkPoolTestGate()
        let secondSubscribed = WorkPoolTestGate()

        defer {
            probe.releaseAndUnblockObservers()
        }

        let firstValue = Task {
            let subscription = await pool.subscribe(to: "first") {
                probe.blockUntilReleased()
                return 1
            }
            await firstSubscribed.open()
            return try await subscription.value()
        }

        await firstSubscribed.wait()
        await probe.waitUntilBlocked()
        try Task.checkCancellation()

        let secondValue = Task {
            let subscription = await pool.subscribe(to: "second") { 2 }
            await secondSubscribed.open()
            return try await subscription.value()
        }

        // If the caller operation occupies the WorkPool actor, this gate waits
        // until the suite time limit cancels the test. Its cancellation-aware
        // wait then lets the defer release the synchronous probe.
        await secondSubscribed.wait()
        try Task.checkCancellation()

        probe.releaseAndUnblockObservers()
        #expect(try await firstValue.value == 1)
        #expect(try await secondValue.value == 2)
    }
}

private enum WorkPoolTestFailure: Error {
    case expected
}

private enum WorkPoolFailureObservation: Equatable {
    case expectedFailure
    case unexpectedFailure
    case unexpectedSuccess
}

private actor WorkPoolTestCounter {
    private(set) var value = 0

    func increment() {
        value += 1
    }
}

private actor WorkPoolTestGate {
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
private actor WorkPoolTestUncancellableGate {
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

private final class WorkPoolSynchronousProbe: @unchecked Sendable {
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

private func drop<Output>(_ subscription: consuming WorkSubscription<Output>) {}

private func expectCancellation<Output>(
    from task: Task<Output, any Error>,
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    do {
        _ = try await task.value
        Issue.record("Expected CancellationError", sourceLocation: sourceLocation)
    } catch is CancellationError {
        // Expected.
    } catch {
        Issue.record("Expected CancellationError, received \(error)", sourceLocation: sourceLocation)
    }
}

private func expectFailure(
    from subscription: consuming WorkSubscription<Int>,
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    do {
        _ = try await subscription.value()
        Issue.record("Expected WorkPoolTestFailure", sourceLocation: sourceLocation)
    } catch WorkPoolTestFailure.expected {
        // Expected.
    } catch {
        Issue.record("Expected WorkPoolTestFailure, received \(error)", sourceLocation: sourceLocation)
    }
}
