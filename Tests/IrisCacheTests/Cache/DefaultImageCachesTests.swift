//
//  DefaultImageCachesTests.swift
//  IrisCacheTests
//
//  Created by weixi on 2026/9/12.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import Iris
import IrisCache
import IrisTestSupport
import Testing

@Suite("Default image caches", .timeLimit(.minutes(1)))
struct DefaultImageCachesTests {
    @Test("The memory budget counts bitmap bytes and preserves recently used images")
    func memoryBudgetAndRecency() async throws {
        let image = try TestImageFactory.platformImage(width: 8, height: 8)
        let bitmap = try TestImageFactory.cgImage(width: 8, height: 8, color: .red)
        let bytes = bitmap.bytesPerRow * bitmap.height
        let caches = try await DefaultImageCaches(memoryByteLimit: bytes * 2)
        let first = try request("first")
        let second = try request("second")
        let third = try request("third")

        caches.imageCache.insert(ImageContainer(image: image, animation: .poster), for: first)
        caches.imageCache.insert(ImageContainer(image: image, animation: .poster), for: second)
        #expect(caches.imageCache.value(for: first)?.image === image)
        caches.imageCache.insert(ImageContainer(image: image, animation: .poster), for: third)

        #expect(caches.imageCache.value(for: second) == nil)
        #expect(caches.imageCache.value(for: first)?.image === image)
        #expect(caches.imageCache.value(for: third)?.image === image)
        #expect(caches.dataCache == nil)
        #expect(await caches.diskUsage == nil)
    }

    @Test("Static and animated results evict each other from one memory budget")
    func staticAndAnimatedResultsShareMemoryBudget() async throws {
        let data = try TestImageFactory.animatedGIF(width: 8, height: 8)
        let decoded = try #require(await ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1))
        guard case let .animated(source) = decoded.animation else {
            Issue.record("The GIF should decode as an animated result")
            return
        }
        let sourceBytes = try #require(source.estimatedRetainedByteCount)
        #expect(sourceBytes >= data.count)

        let image = try TestImageFactory.platformImage(width: 8, height: 8)
        let bitmap = try TestImageFactory.cgImage(width: 8, height: 8, color: .red)
        let bitmapBytes = bitmap.bytesPerRow * bitmap.height
        let caches = try await DefaultImageCaches(memoryByteLimit: bitmapBytes * 2 + sourceBytes - 1)
        let still = ImageContainer(image: image, animation: .poster)
        let animated = ImageContainer(image: image, animation: decoded.animation)
        let stillRequest = try request("still")
        let animatedRequest = try request("animated")

        caches.imageCache.insert(still, for: stillRequest)
        caches.imageCache.insert(animated, for: animatedRequest)
        #expect(caches.imageCache.value(for: stillRequest) == nil)
        #expect(caches.imageCache.value(for: animatedRequest)?.image === image)

        caches.imageCache.insert(still, for: stillRequest)
        #expect(caches.imageCache.value(for: stillRequest)?.image === image)
        #expect(caches.imageCache.value(for: animatedRequest) == nil)
    }

    @Test("The default memory cache returns the same playable GIF result")
    func defaultMemoryCacheReusesGIF() async throws {
        let client = DefaultCachesClient(data: try TestImageFactory.animatedGIF())
        let caches = try await DefaultImageCaches()
        let pipeline = ImagePipeline(networkClient: client, imageCache: caches.imageCache)
        let request = try request("animation")

        let first = try await pipeline.image(for: request)
        let hit = try await pipeline.image(for: request)

        #expect(hit.image === first.image)
        guard case let .animated(source) = first.animation,
              case let .animated(hitSource) = hit.animation
        else {
            Issue.record("Both results should remain playable")
            return
        }
        #expect(hitSource.instanceIdentity == source.instanceIdentity)
        #expect(await client.requestCount == 1)
    }

    @Test("An oversized memory candidate does not evict an admitted image")
    func oversizedMemoryCandidateIsRejected() async throws {
        let small = try TestImageFactory.platformImage(width: 8, height: 8)
        let bitmap = try TestImageFactory.cgImage(width: 8, height: 8, color: .red)
        let caches = try await DefaultImageCaches(
            memoryByteLimit: bitmap.bytesPerRow * bitmap.height,
        )
        let first = try request("first")
        let second = try request("second")
        caches.imageCache.insert(ImageContainer(image: small, animation: .poster), for: first)
        caches.imageCache.insert(
            ImageContainer(image: try TestImageFactory.platformImage(width: 128, height: 128), animation: .poster),
            for: second,
        )

        #expect(caches.imageCache.value(for: first)?.image === small)
        #expect(caches.imageCache.value(for: second) == nil)
    }

    @Test("Replacing and removing memory values releases their recorded budget")
    func memoryReplacementAccounting() async throws {
        let first = try TestImageFactory.platformImage(width: 8, height: 8)
        let replacement = try TestImageFactory.platformImage(width: 8, height: 8)
        let bitmap = try TestImageFactory.cgImage(width: 8, height: 8, color: .red)
        let caches = try await DefaultImageCaches(
            memoryByteLimit: bitmap.bytesPerRow * bitmap.height * 2,
        )
        let a = try request("a")
        let b = try request("b")
        let c = try request("c")
        caches.imageCache.insert(ImageContainer(image: first, animation: .poster), for: a)
        caches.imageCache.insert(ImageContainer(image: first, animation: .poster), for: b)
        caches.imageCache.insert(ImageContainer(image: replacement, animation: .poster), for: a)
        #expect(caches.imageCache.value(for: a)?.image === replacement)
        #expect(caches.imageCache.value(for: b)?.image === first)

        caches.imageCache.removeValue(for: a)
        caches.imageCache.insert(ImageContainer(image: replacement, animation: .poster), for: c)
        #expect(caches.imageCache.value(for: a) == nil)
        #expect(caches.imageCache.value(for: b)?.image === first)
        #expect(caches.imageCache.value(for: c)?.image === replacement)
    }

    @Test("A zero memory budget disables admission")
    func zeroMemoryBudget() async throws {
        let caches = try await DefaultImageCaches(memoryByteLimit: 0)
        let request = try request("zero")
        caches.imageCache.insert(ImageContainer(image: try TestImageFactory.platformImage(), animation: .poster), for: request)
        #expect(caches.imageCache.value(for: request) == nil)
    }

    @Test("A disk initialization failure reports once and preserves memory-backed loading")
    func initializationFailureFallsBackToMemory() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let foreignURL = directory.appendingPathComponent("keep.txt")
        let foreignData = Data("unowned file".utf8)
        try foreignData.write(to: foreignURL)
        let failures = InitializationFailures()
        let caches = try await DefaultImageCaches(
            disk: .init(directory: directory),
            onDiskInitializationFailure: failures.record,
        )
        let client = DefaultCachesClient(
            data: try TestImageFactory.encodedImage(width: 8, height: 8),
        )
        let pipeline = ImagePipeline(
            networkClient: client,
            imageCache: caches.imageCache,
            dataCache: caches.dataCache,
        )
        let request = try request("fallback")

        let first = try await pipeline.image(for: request)
        let second = try await pipeline.image(for: request)

        #expect(first.image === second.image)
        #expect(await client.requestCount == 1)
        #expect(failures.count == 1)
        #expect(caches.dataCache == nil)
        #expect(await caches.diskUsage == nil)
        #expect(try Data(contentsOf: foreignURL) == foreignData)
    }

    @Test("Network bytes survive a new cache instance and clear with memory")
    func diskRecoveryAndManagement() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let request = try request("persistent?quality=80")
        let data = try TestImageFactory.encodedImage(width: 8, height: 8)
        try await populateFromNetwork(directory: directory, request: request, data: data)

        let caches = try await DefaultImageCaches(disk: .init(directory: directory))
        let disk = try #require(caches.dataCache)
        let usage = try #require(await caches.diskUsage)
        #expect(usage > 0)
        #expect(try await disk.value(for: request.url) == data)
        let differentURL = URL(string: "https://example.test/persistent?quality=90")!
        #expect(try await disk.value(for: differentURL) == nil)
        let client = DefaultCachesClient(data: nil)
        let pipeline = ImagePipeline(
            networkClient: client,
            imageCache: caches.imageCache,
            dataCache: disk,
        )

        _ = try await pipeline.image(for: request)
        #expect(await client.requestCount == 0)
        #expect(caches.imageCache.value(for: request) != nil)

        try await caches.removeAll()

        #expect(caches.imageCache.value(for: request) == nil)
        #expect(try await disk.value(for: request.url) == nil)
        #expect(await caches.diskUsage == 0)
    }

    @Test("A zero disk budget admits no data")
    func zeroDiskBudget() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let caches = try await DefaultImageCaches(disk: .init(directory: directory, byteLimit: 0))
        let disk = try #require(caches.dataCache)
        let url = try request("zero").url
        try await disk.insert(Data([1, 2, 3]), for: url)
        #expect(try await disk.value(for: url) == nil)
        #expect(await caches.diskUsage == 0)
    }

    @Test("Expired disk data is removed when the next instance starts", arguments: [true, false])
    func expirationIsConfiguredPerInstance(useTTL: Bool) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let request = try request("expired")
        try await populateFromNetwork(
            directory: directory,
            request: request,
            data: TestImageFactory.encodedImage(width: 8, height: 8),
        )

        let caches = try await DefaultImageCaches(disk: .init(
            directory: directory,
            timeToLive: useTTL ? .zero : nil,
            timeToIdle: useTTL ? nil : .zero,
        ))
        let disk = try #require(caches.dataCache)
        #expect(try await disk.value(for: request.url) == nil)
        #expect(await caches.diskUsage == 0)
    }

    @Test("Explicit clear reports disk failure without deleting unowned files")
    func clearFailureIsVisible() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let caches = try await DefaultImageCaches(disk: .init(directory: directory))
        let disk = try #require(caches.dataCache)
        let request = try request("clear")
        caches.imageCache.insert(ImageContainer(image: try TestImageFactory.platformImage(), animation: .poster), for: request)
        try await disk.insert(Data([1]), for: request.url)
        let foreignURL = directory.appendingPathComponent("unexpected.txt")
        try Data([2]).write(to: foreignURL)

        await #expect(throws: (any Error).self) {
            try await caches.removeAll()
        }

        #expect(caches.imageCache.value(for: request) == nil)
        #expect(try Data(contentsOf: foreignURL) == Data([2]))
    }

    @Test("Cancellation before initialization performs no filesystem work")
    func cancelledInitialization() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("not-created")
        let failures = InitializationFailures()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await DefaultImageCaches(
                disk: .init(directory: directory),
                onDiskInitializationFailure: failures.record,
            )
        }

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(failures.count == 0)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test("Cancellation during initialization failure reporting remains cancellation")
    func initializationFailureDoesNotSwallowCancellation() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data([1]).write(to: directory.appendingPathComponent("unowned"))
        let failures = InitializationFailures()
        let task = Task {
            try await DefaultImageCaches(
                disk: .init(directory: directory),
                onDiskInitializationFailure: { error in
                    failures.record(error)
                    withUnsafeCurrentTask { $0?.cancel() }
                },
            )
        }

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(failures.count == 1)
    }
}

private func request(_ resource: String) throws -> ImageRequest {
    try ImageRequest(url: URL(string: "https://example.test/\(resource)")!, displayScale: 1)
}

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("IrisDefaultCaches-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func populateFromNetwork(directory: URL, request: ImageRequest, data: Data) async throws {
    let caches = try await DefaultImageCaches(disk: .init(directory: directory))
    let client = DefaultCachesClient(data: data)
    let pipeline = ImagePipeline(
        networkClient: client,
        imageCache: caches.imageCache,
        dataCache: caches.dataCache,
    )
    _ = try await pipeline.image(for: request)
    #expect(await client.requestCount == 1)
    #expect(caches.dataCache != nil)
}

private actor DefaultCachesClient: NetworkClient {
    enum Failure: Error { case unexpectedNetworkRequest }

    let data: Data?
    private(set) var requestCount = 0

    init(data: Data?) { self.data = data }

    func request(for url: URL) async throws -> NetworkRequest {
        requestCount += 1
        guard let data else { throw Failure.unexpectedNetworkRequest }
        return NetworkRequest(identity: NetworkRequest.Identity(url)) {
            NetworkResponse(data: data, urlResponse: nil)
        }
    }
}

private final class InitializationFailures: @unchecked Sendable {
    private let lock = NSLock()
    private var errors: [any Error] = []

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return errors.count
    }

    func record(_ error: any Error) {
        lock.lock()
        defer { lock.unlock() }
        errors.append(error)
    }
}
