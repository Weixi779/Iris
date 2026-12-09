//
//  DefaultImageCaches.swift
//  Iris
//
//  Created by weixi on 2026/9/12.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import Iris
import OSLog

/// Instance-owned LRU caches ready to inject into one image pipeline.
///
/// Keys preserve the complete resource URL. Memory keys also include the
/// requested pixel target, display scale and ordered processor identifiers.
/// Use separate instances and disk directories for incompatible accounts or
/// resource scopes.
public final class DefaultImageCaches: Sendable {
    public struct DiskConfiguration: Sendable {
        /// A dedicated directory owned by one cache instance in one process.
        /// Use a directory under the application's caches directory, not a
        /// directory containing documents or other independently owned files.
        public let directory: URL

        /// A soft budget for observed resident-file allocation, in bytes.
        public let byteLimit: Int
        public let timeToLive: Duration?
        public let timeToIdle: Duration?

        public init(
            directory: URL,
            byteLimit: Int = 256 * 1024 * 1024,
            timeToLive: Duration? = nil,
            timeToIdle: Duration? = nil,
        ) {
            self.directory = directory
            self.byteLimit = byteLimit
            self.timeToLive = timeToLive
            self.timeToIdle = timeToIdle
        }
    }

    public let imageCache: ImageCache

    /// `nil` when disk caching was omitted or could not be initialized.
    public let dataCache: ImageDataCache?

    private let diskStore: DefaultImageDataStore?

    /// Creates caches with the image container share of a combined memory budget.
    public convenience init(
        memoryConfiguration: ImageMemoryConfiguration,
        disk: DiskConfiguration? = nil,
        onDiskInitializationFailure: (@Sendable (any Error) -> Void)? = nil,
    ) async throws {
        try await self.init(
            memoryByteLimit: memoryConfiguration.imageCacheByteLimit,
            disk: disk,
            onDiskInitializationFailure: onDiskInitializationFailure,
        )
    }

    /// Creates caches with an automatically managed image store for one Pipeline.
    public convenience init(
        memory: ImageMemoryBudget,
        disk: DiskConfiguration? = nil,
        onDiskInitializationFailure: (@Sendable (any Error) -> Void)? = nil,
    ) async throws {
        try Task.checkCancellation()
        try await self.init(
            imageCache: ImageCache(memory: memory),
            disk: disk,
            onDiskInitializationFailure: onDiskInitializationFailure,
        )
    }

    /// Creates ready-to-use caches. A disk initialization failure is reported
    /// and leaves memory caching available; cancellation still throws.
    ///
    /// `memoryByteLimit` must be nonnegative; zero disables memory admission.
    /// Static and animated results share this budget. Costs include the bitmap
    /// and any retained animation source. Results with unknown costs are skipped.
    /// Omitting `disk` creates memory caching only.
    ///
    /// Initialization failures go to `onDiskInitializationFailure`, or the
    /// system log when it is `nil`. This synchronous callback should return
    /// promptly and has no main-thread guarantee. Once initialized, read/write
    /// failure reporting belongs to `ImagePipeline.onDataCacheFailure`.
    public convenience init(
        memoryByteLimit: Int = 64 * 1024 * 1024,
        disk: DiskConfiguration? = nil,
        onDiskInitializationFailure: (@Sendable (any Error) -> Void)? = nil,
    ) async throws {
        try Task.checkCancellation()
        precondition(memoryByteLimit >= 0, "Memory byte limit must not be negative")
        try await self.init(
            imageCache: ImageCache(defaultMemoryByteLimit: memoryByteLimit),
            disk: disk,
            onDiskInitializationFailure: onDiskInitializationFailure,
        )
    }

    private init(
        imageCache: ImageCache,
        disk: DiskConfiguration?,
        onDiskInitializationFailure: (@Sendable (any Error) -> Void)?,
    ) async throws {
        self.imageCache = imageCache

        var diskStore: DefaultImageDataStore?
        if let disk {
            do {
                diskStore = try await DefaultImageDataStore(configuration: disk)
            } catch {
                if error is CancellationError { throw error }
                if let onDiskInitializationFailure {
                    onDiskInitializationFailure(error)
                } else {
                    Self.logger.error(
                        "Image data cache initialization failed for \(disk.directory.path): \(String(describing: error))",
                    )
                }
            }
        }
        try Task.checkCancellation()
        self.diskStore = diskStore
        dataCache = diskStore.map { ImageDataCache(store: $0) }
    }

    /// The most recently observed allocation of resident data files, in bytes.
    /// The snapshot waits for preceding store work. It excludes staging files
    /// and directory metadata; it is not a filesystem quota or a folder scan.
    /// `nil` means this instance has no initialized disk store.
    public var diskUsage: Int? {
        get async {
            await diskStore?.usage
        }
    }

    /// Clears memory, then awaits disk removal. Disk errors remain visible.
    /// Cancellation before starting leaves both caches alone. This operation
    /// is not transactional and does not cancel concurrent pipeline loads,
    /// which may subsequently populate the caches again.
    public func removeAll() async throws {
        try Task.checkCancellation()
        imageCache.removeAll()
        try await dataCache?.removeAll()
        try Task.checkCancellation()
    }

    private static let logger = Logger(
        subsystem: "dev.weixi.Iris",
        category: "ImageDataCache",
    )
}
