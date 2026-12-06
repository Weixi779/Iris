//
//  DefaultImageDataStore.swift
//  Iris
//
//  Created by weixi on 2026/9/12.
//  Copyright © 2026 Iris. All rights reserved.
//

import CryptoKit
import Dispatch
import Foundation
import Iris

/// The serial queue owns all filesystem operations and mutable cache state.
/// Queued operations run through completion/recovery even after cancellation.
final class DefaultImageDataStore: ImageDataStoring, @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.weixi.Iris.ImageDataCache.IO")
    private var state: State

    init(
        configuration: DefaultImageCaches.DiskConfiguration,
        fileSystem: any ImageCacheFileSystem = FoundationImageCacheFileSystem(),
        now: @escaping @Sendable () -> Date = { Date() },
    ) async throws {
        guard configuration.directory.isFileURL, configuration.byteLimit >= 0,
              configuration.timeToLive.map({ $0 >= .zero }) ?? true,
              configuration.timeToIdle.map({ $0 >= .zero }) ?? true
        else { throw ImageDiskCacheError.invalidConfiguration }
        state = State(configuration: configuration, fileSystem: fileSystem, now: now)
        try await perform { try $0.start() }
    }

    var usage: Int {
        get async {
            await withCheckedContinuation { continuation in
                queue.async { [self] in continuation.resume(returning: state.usage) }
            }
        }
    }

    func value(for key: String) async throws -> Data? {
        let name = Self.filename(for: key)
        return try await perform { try $0.value(for: name) }
    }

    func insert(_ data: Data, for key: String) async throws {
        let name = Self.filename(for: key)
        try await perform { try $0.insert(data, for: name) }
    }

    func removeValue(for key: String) async throws {
        let name = Self.filename(for: key)
        try await perform { state in
            try state.requireAvailable()
            try state.remove(name)
        }
    }

    func removeAll() async throws {
        try await perform { try $0.removeAll() }
    }

    private func perform<Output: Sendable>(
        _ operation: @escaping @Sendable (inout State) throws -> Output,
    ) async throws -> Output {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do { continuation.resume(returning: try operation(&state)) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    private static func filename(for key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private struct Resident {
        let cost: Int
        let writtenAt: Date
        var accessedAt: Date
    }

    private struct State {
        static let markerName = ".iris-image-cache"
        static let marker = Data("Iris.ImageDataCache.v1\n".utf8)
        static let temporaryPrefix = ".iris-write-"

        let configuration: DefaultImageCaches.DiskConfiguration
        let fileSystem: any ImageCacheFileSystem
        let now: @Sendable () -> Date
        var residents: [String: Resident] = [:]
        var recency = CacheRecency<String>()
        var usage = 0
        var isAvailable = true

        var directory: URL { configuration.directory }
        func url(for name: String) -> URL { directory.appendingPathComponent(name) }

        mutating func start() throws {
            try rebuild()
            try removeExpired(at: now())
            try trim()
        }

        func requireAvailable() throws {
            guard isAvailable else { throw ImageDiskCacheError.unavailable }
        }

        mutating func value(for name: String) throws -> Data? {
            try requireAvailable()
            guard var resident = residents[name] else { return nil }
            let date = now()
            if isExpired(resident, at: date) {
                try remove(name)
                return nil
            }
            do {
                let data = try fileSystem.read(at: url(for: name))
                try fileSystem.setDates(at: url(for: name), writtenAt: nil, accessedAt: date)
                resident.accessedAt = date
                residents[name] = resident
                recency.touch(name)
                return data
            } catch where isMissingCacheFile(error) {
                forget(name)
                return nil
            }
        }

        mutating func insert(_ data: Data, for name: String) throws {
            try requireAvailable()
            guard configuration.byteLimit > 0, data.count <= configuration.byteLimit,
                  configuration.timeToLive != .zero, configuration.timeToIdle != .zero
            else { return }

            let temporary = url(for: Self.temporaryPrefix + UUID().uuidString)
            do {
                // An OS purge may have removed the directory while this
                // instance remained alive. Re-establish ownership before writing.
                do {
                    try validateMarker()
                } catch where isMissingCacheFile(error) {
                    try rebuild()
                }
                try fileSystem.write(data, to: temporary, atomically: false)
                let date = now()
                try fileSystem.setDates(at: temporary, writtenAt: date, accessedAt: date)
                guard try resident(at: temporary).cost <= configuration.byteLimit else {
                    try fileSystem.remove(at: temporary)
                    return
                }
                try fileSystem.publish(temporary, to: url(for: name))
                let published = try resident(at: url(for: name))
                try record(published, for: name)
                try removeExpired(at: date)
                try trim()
            } catch {
                // Publication or trimming may already have changed the disk.
                // Rebuild from files before allowing another operation.
                throw recover(after: error)
            }
        }

        mutating func remove(_ name: String) throws {
            do { try fileSystem.remove(at: url(for: name)) }
            catch where isMissingCacheFile(error) {}
            forget(name)
        }

        mutating func removeAll() throws {
            do {
                // Validate the entire namespace before deleting any value.
                let inventory = try inventory()
                for item in inventory where item.lastPathComponent != Self.markerName {
                    do { try fileSystem.remove(at: item) }
                    catch where isMissingCacheFile(error) {}
                    forget(item.lastPathComponent)
                }
                residents = [:]
                recency = CacheRecency()
                usage = 0
                isAvailable = true
            } catch {
                throw recover(after: error)
            }
        }

        mutating func trim() throws {
            let high = Int(Double(configuration.byteLimit) * 0.95)
            let low = Int(Double(configuration.byteLimit) * 0.90)
            guard usage > high else { return }
            while usage > low, let name = recency.oldest {
                try remove(name)
            }
        }

        mutating func removeExpired(at date: Date) throws {
            guard configuration.timeToLive != nil || configuration.timeToIdle != nil else { return }
            for (name, resident) in residents where isExpired(resident, at: date) {
                try remove(name)
            }
        }

        mutating func forget(_ name: String) {
            if let resident = residents.removeValue(forKey: name) { usage -= resident.cost }
            recency.remove(name)
        }

        mutating func record(_ resident: Resident, for name: String) throws {
            let base = usage - (residents[name]?.cost ?? 0)
            let (sum, overflow) = base.addingReportingOverflow(resident.cost)
            guard !overflow else { throw ImageDiskCacheError.invalidMetadata(url(for: name)) }
            residents[name] = resident
            recency.touch(name)
            usage = sum
        }

        func isExpired(_ resident: Resident, at date: Date) -> Bool {
            func reached(_ duration: Duration?, since start: Date) -> Bool {
                guard let duration else { return false }
                let parts = duration.components
                let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
                return date.timeIntervalSince(start) >= seconds
            }
            return reached(configuration.timeToLive, since: resident.writtenAt)
                || reached(configuration.timeToIdle, since: resident.accessedAt)
        }

        func resident(at url: URL) throws -> Resident {
            let metadata = try fileSystem.metadata(at: url)
            guard metadata.kind == .file, metadata.allocatedByteCount >= 0,
                  metadata.byteCount >= 0,
                  let writtenAt = metadata.writtenAt, let accessedAt = metadata.accessedAt
            else { throw ImageDiskCacheError.invalidMetadata(url) }
            return Resident(cost: metadata.allocatedByteCount, writtenAt: writtenAt, accessedAt: accessedAt)
        }

        func validateMarker() throws {
            let markerURL = url(for: Self.markerName)
            let metadata = try fileSystem.metadata(at: markerURL)
            guard metadata.kind == .file, metadata.byteCount == Self.marker.count,
                  try fileSystem.read(at: markerURL) == Self.marker
            else { throw ImageDiskCacheError.invalidMarker }
        }

        func inventory() throws -> [URL] {
            try fileSystem.createDirectory(at: directory)
            guard try fileSystem.metadata(at: directory).kind == .directory else {
                throw ImageDiskCacheError.invalidDirectory(directory)
            }
            let items = try fileSystem.contents(at: directory)
            if items.isEmpty {
                try fileSystem.write(Self.marker, to: url(for: Self.markerName), atomically: true)
                return []
            }
            try validateMarker()
            // Classify everything first, including hidden files and symlinks.
            for item in items {
                let name = item.lastPathComponent
                let isResident = name.utf8.count == 64 && name.utf8.allSatisfy {
                    (48...57).contains($0) || (97...102).contains($0)
                }
                let isTemporary = name.hasPrefix(Self.temporaryPrefix)
                    && UUID(uuidString: String(name.dropFirst(Self.temporaryPrefix.count))) != nil
                guard (name == Self.markerName || isResident || isTemporary),
                      try fileSystem.metadata(at: item).kind == .file else {
                    throw ImageDiskCacheError.invalidEntry(item)
                }
            }
            return items
        }

        mutating func rebuild() throws {
            let items = try inventory()
            var recovered: [(String, Resident)] = []
            for item in items where item.lastPathComponent != Self.markerName {
                if item.lastPathComponent.hasPrefix(Self.temporaryPrefix) {
                    do { try fileSystem.remove(at: item) }
                    catch where isMissingCacheFile(error) {}
                } else {
                    do { recovered.append((item.lastPathComponent, try resident(at: item))) }
                    catch where isMissingCacheFile(error) {}
                }
            }
            recovered.sort {
                if $0.1.accessedAt == $1.1.accessedAt { return $0.0 < $1.0 }
                return $0.1.accessedAt < $1.1.accessedAt
            }
            var total = 0
            for (_, resident) in recovered {
                let (sum, overflow) = total.addingReportingOverflow(resident.cost)
                guard !overflow else { throw ImageDiskCacheError.invalidMetadata(directory) }
                total = sum
            }
            residents = Dictionary(uniqueKeysWithValues: recovered)
            recency = CacheRecency()
            for (name, _) in recovered { recency.touch(name) }
            usage = total
            isAvailable = true
        }

        mutating func recover(after error: any Error) -> any Error {
            do {
                try rebuild()
                return error
            } catch let recovery {
                isAvailable = false
                return ImageDiskCacheError.recoveryFailed(operation: error, recovery: recovery)
            }
        }
    }
}
