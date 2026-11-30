//
//  DefaultImageDataStoreTests.swift
//  IrisCacheTests
//
//  Created by weixi on 2026/9/12.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
@testable import IrisCache
import IrisTestSupport
import Testing

@Suite("Default disk cache recovery", .timeLimit(.minutes(1)))
struct DefaultImageDataStoreTests {
    @Test(
        "A failed replacement reconciles the published value before the next operation",
        arguments: [FileOperation.publish, .afterPublish],
    )
    fileprivate func replacementFailure(operation: FileOperation) async throws {
        let fixture = try DiskFixture()
        defer { fixture.cleanUp() }
        let store = try await fixture.store()
        let old = Data(repeating: 1, count: 8_192)
        let new = Data(repeating: 2, count: 16_384)
        try await store.insert(old, for: "key")
        fixture.fileSystem.fail(operation)

        await #expect(throws: InjectedDiskFailure.self) { try await store.insert(new, for: "key") }

        #expect(try await store.value(for: "key") == (operation == .publish ? old : new))
        #expect(try await store.usage == fixture.residentAllocation())
        #expect(try fixture.stagingFiles().isEmpty)
        try await store.insert(Data([3]), for: "next")
        #expect(try await store.value(for: "next") == Data([3]))
    }

    @Test("Failed recovery blocks reads and writes until explicit clear succeeds")
    func recoveryFailureDisablesStore() async throws {
        let fixture = try DiskFixture()
        defer { fixture.cleanUp() }
        let store = try await fixture.store()
        try await store.insert(Data([1]), for: "key")
        fixture.fileSystem.fail(.afterPublish)
        fixture.fileSystem.fail(.contents)

        do {
            try await store.insert(Data([2]), for: "key")
            Issue.record("The injected publication and recovery failures were lost")
        } catch ImageDiskCacheError.recoveryFailed(let operation, let recovery) {
            #expect(operation is InjectedDiskFailure)
            #expect(recovery is InjectedDiskFailure)
        }
        await #expect {
            _ = try await store.value(for: "key")
        } throws: {
            if case ImageDiskCacheError.unavailable = $0 { true } else { false }
        }
        await #expect {
            try await store.insert(Data([3]), for: "next")
        } throws: {
            if case ImageDiskCacheError.unavailable = $0 { true } else { false }
        }

        try await store.removeAll()
        #expect(await store.usage == 0)
        try await store.insert(Data([4]), for: "key")
        #expect(try await store.value(for: "key") == Data([4]))
    }

    @Test("Partial clear failure retains only files that still exist")
    func partialClearRecovery() async throws {
        let fixture = try DiskFixture()
        defer { fixture.cleanUp() }
        let store = try await fixture.store()
        try await store.insert(Data([1]), for: "first")
        try await store.insert(Data([2]), for: "second")
        fixture.fileSystem.fail(.remove, after: 1)

        await #expect(throws: InjectedDiskFailure.self) { try await store.removeAll() }

        let first = try await store.value(for: "first")
        let second = try await store.value(for: "second")
        #expect([first, second].compactMap { $0 }.count == 1)
        #expect(try await store.usage == fixture.residentAllocation())
        try await store.removeAll()
        #expect(await store.usage == 0)
    }

    @Test("Failure to persist access time remains observable")
    func touchFailure() async throws {
        let fixture = try DiskFixture()
        defer { fixture.cleanUp() }
        let store = try await fixture.store()
        try await store.insert(Data([1]), for: "key")
        fixture.fileSystem.fail(.dates)

        await #expect(throws: InjectedDiskFailure.self) { _ = try await store.value(for: "key") }
        #expect(try await store.value(for: "key") == Data([1]))
    }

    @Test("Persisted access order controls eviction after reopening")
    func diskLRUAcrossRestart() async throws {
        let fixture = try DiskFixture()
        defer { fixture.cleanUp() }
        let cost: Int
        do {
            let seed = try await fixture.store()
            try await seed.insert(Data(repeating: 1, count: 16_384), for: "first")
            cost = await seed.usage
            fixture.clock.advance(10)
            try await seed.insert(Data(repeating: 2, count: 16_384), for: "second")
            fixture.clock.advance(10)
            _ = try await seed.value(for: "first")
        }
        let store = try await fixture.store(byteLimit: cost * 9 / 4)
        fixture.clock.advance(10)
        try await store.insert(Data(repeating: 3, count: 16_384), for: "third")

        #expect(try await store.value(for: "second") == nil)
        #expect(try await store.value(for: "first") != nil)
        #expect(try await store.value(for: "third") != nil)
        #expect(await store.usage == cost * 2)
    }

    @Test("An oversized disk replacement preserves its old value and other residents")
    func oversizedReplacement() async throws {
        let fixture = try DiskFixture()
        defer { fixture.cleanUp() }
        let store = try await fixture.store(byteLimit: 65_536)
        try await store.insert(Data([1]), for: "first")
        try await store.insert(Data([2]), for: "second")
        let before = await store.usage
        try await store.insert(Data(repeating: 3, count: 65_537), for: "first")

        #expect(try await store.value(for: "first") == Data([1]))
        #expect(try await store.value(for: "second") == Data([2]))
        #expect(await store.usage == before)
    }

    @Test("Reads extend idle expiry but not lifetime; replacement resets lifetime")
    func expirationAndReplacement() async throws {
        let fixture = try DiskFixture()
        defer { fixture.cleanUp() }
        let store = try await fixture.store(timeToLive: .seconds(30), timeToIdle: .seconds(15))
        try await store.insert(Data([1]), for: "key")
        fixture.clock.advance(10)
        #expect(try await store.value(for: "key") == Data([1]))
        fixture.clock.advance(10)
        #expect(try await store.value(for: "key") == Data([1]))
        fixture.clock.advance(11)
        #expect(try await store.value(for: "key") == nil)

        try await store.insert(Data([2]), for: "key")
        fixture.clock.advance(10)
        try await store.insert(Data([3]), for: "key")
        fixture.clock.advance(10)
        #expect(try await store.value(for: "key") == Data([3]))
        fixture.clock.advance(11)
        #expect(try await store.value(for: "key") == Data([3]))
        fixture.clock.advance(16)
        #expect(try await store.value(for: "key") == nil)
    }

    @Test("Writing removes unrelated expired data, and an OS purge is recoverable")
    func expiryCleanupAndDirectoryPurge() async throws {
        let fixture = try DiskFixture()
        defer { fixture.cleanUp() }
        let store = try await fixture.store(timeToLive: .seconds(5))
        try await store.insert(Data(repeating: 1, count: 16_384), for: "expired")
        fixture.clock.advance(6)
        try await store.insert(Data(repeating: 2, count: 16_384), for: "fresh")
        #expect(try fixture.residentFiles().count == 1)
        #expect(try await store.value(for: "expired") == nil)

        try FileManager.default.removeItem(at: fixture.directory)
        #expect(try await store.value(for: "fresh") == nil)
        try await store.insert(Data([3]), for: "recovered")
        #expect(try await store.value(for: "recovered") == Data([3]))
        #expect(try await store.usage == fixture.residentAllocation())
    }

    @Test("Cancellation after publication waits for the admitted operation to finish")
    func cancellationAfterSideEffect() async throws {
        let fixture = try DiskFixture()
        defer { fixture.cleanUp() }
        let store = try await fixture.store()
        let published = TestGate()
        let release = DispatchSemaphore(value: 0)
        fixture.fileSystem.onPublication = {
            Task { await published.open() }
            // Blocks only the store's I/O queue, never a cooperative executor.
            release.wait()
        }
        let task = Task { try await store.insert(Data([1]), for: "key") }
        await published.wait()
        task.cancel()
        release.signal()
        try await task.value

        #expect(try await store.value(for: "key") == Data([1]))
        #expect(try await store.usage == fixture.residentAllocation())
    }
}

private struct DiskFixture {
    let directory: URL
    let fileSystem = FaultingFileSystem()
    let clock = DiskTestClock()

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("IrisDisk-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func store(
        byteLimit: Int = 256 * 1024 * 1024,
        timeToLive: Duration? = nil,
        timeToIdle: Duration? = nil,
    ) async throws -> DefaultImageDataStore {
        try await DefaultImageDataStore(
            configuration: .init(
                directory: directory,
                byteLimit: byteLimit,
                timeToLive: timeToLive,
                timeToIdle: timeToIdle,
            ),
            fileSystem: fileSystem,
            now: clock.now,
        )
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }

    func residentFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasPrefix(".") }
    }

    func stagingFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".iris-write-") }
    }

    func residentAllocation() throws -> Int {
        try residentFiles().reduce(0) {
            try $0 + FoundationImageCacheFileSystem().metadata(at: $1).allocatedByteCount
        }
    }
}

private final class DiskTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date().addingTimeInterval(-86_400)
    func now() -> Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date.addTimeInterval(seconds) } }
}

private enum FileOperation: Hashable, Sendable { case contents, dates, publish, afterPublish, remove }
private struct InjectedDiskFailure: Error {}

private final class FaultingFileSystem: ImageCacheFileSystem, @unchecked Sendable {
    private let base = FoundationImageCacheFileSystem()
    private let lock = NSLock()
    private var failures: [FileOperation: Int] = [:]
    private var publication: (@Sendable () -> Void)?

    var onPublication: (@Sendable () -> Void)? {
        get { lock.withLock { publication } }
        set { lock.withLock { publication = newValue } }
    }

    func fail(_ operation: FileOperation, after skippedMatches: Int = 0) {
        lock.withLock { failures[operation] = skippedMatches }
    }

    private func check(_ operation: FileOperation) throws {
        let fail = lock.withLock {
            guard let remaining = failures[operation] else { return false }
            if remaining > 0 { failures[operation] = remaining - 1; return false }
            failures.removeValue(forKey: operation)
            return true
        }
        if fail { throw InjectedDiskFailure() }
    }

    func createDirectory(at url: URL) throws { try base.createDirectory(at: url) }
    func contents(at url: URL) throws -> [URL] {
        try check(.contents)
        return try base.contents(at: url).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    func read(at url: URL) throws -> Data { try base.read(at: url) }
    func write(_ data: Data, to url: URL, atomically: Bool) throws {
        try base.write(data, to: url, atomically: atomically)
    }
    func metadata(at url: URL) throws -> ImageCacheFileMetadata { try base.metadata(at: url) }
    func setDates(at url: URL, writtenAt: Date?, accessedAt: Date) throws {
        try check(.dates)
        try base.setDates(at: url, writtenAt: writtenAt, accessedAt: accessedAt)
    }
    func publish(_ temporary: URL, to destination: URL) throws {
        try check(.publish)
        try base.publish(temporary, to: destination)
        onPublication?()
        try check(.afterPublish)
    }
    func remove(at url: URL) throws {
        try check(.remove)
        try base.remove(at: url)
    }
}
