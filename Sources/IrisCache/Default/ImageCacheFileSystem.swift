//
//  ImageCacheFileSystem.swift
//  Iris
//
//  Created by weixi on 2026/9/12.
//  Copyright © 2026 Iris. All rights reserved.
//

import Darwin
import Foundation

struct ImageCacheFileMetadata: Sendable {
    enum Kind: Sendable { case file, directory, other }
    let kind: Kind
    let byteCount: Int
    let allocatedByteCount: Int
    let writtenAt: Date?
    let accessedAt: Date?
}

/// Internal I/O boundary for deterministic filesystem failures in tests.
protocol ImageCacheFileSystem: Sendable {
    func createDirectory(at url: URL) throws
    func contents(at url: URL) throws -> [URL]
    func read(at url: URL) throws -> Data
    func write(_ data: Data, to url: URL, atomically: Bool) throws
    func metadata(at url: URL) throws -> ImageCacheFileMetadata
    func setDates(at url: URL, writtenAt: Date?, accessedAt: Date) throws
    func publish(_ temporary: URL, to destination: URL) throws
    func remove(at url: URL) throws
}

struct FoundationImageCacheFileSystem: ImageCacheFileSystem {
    func createDirectory(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func contents(at url: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
    }

    func read(at url: URL) throws -> Data { try Data(contentsOf: url) }

    func write(_ data: Data, to url: URL, atomically: Bool) throws {
        try data.write(to: url, options: atomically ? .atomic : [])
    }

    func metadata(at url: URL) throws -> ImageCacheFileMetadata {
        // URL resource values are cached. Re-read the final path after writes
        // and replacements instead of reusing a URL's previous metadata.
        var freshURL = URL(fileURLWithPath: url.path)
        freshURL.removeAllCachedResourceValues()
        let values = try freshURL.resourceValues(forKeys: [
            .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
            .fileSizeKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
            .creationDateKey, .contentModificationDateKey,
        ])
        let kind: ImageCacheFileMetadata.Kind
        if values.isSymbolicLink == true { kind = .other }
        else if values.isDirectory == true { kind = .directory }
        else if values.isRegularFile == true { kind = .file }
        else { kind = .other }
        let bytes = values.fileSize ?? 0
        return ImageCacheFileMetadata(
            kind: kind,
            byteCount: bytes,
            allocatedByteCount: values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? bytes,
            writtenAt: values.creationDate,
            accessedAt: values.contentModificationDate,
        )
    }

    func setDates(at url: URL, writtenAt: Date?, accessedAt: Date) throws {
        var attributes: [FileAttributeKey: Any] = [.modificationDate: accessedAt]
        if let writtenAt { attributes[.creationDate] = writtenAt }
        try FileManager.default.setAttributes(attributes, ofItemAtPath: url.path)
    }

    func publish(_ temporary: URL, to destination: URL) throws {
        let exists: Bool
        do {
            guard try metadata(at: destination).kind == .file else {
                throw ImageDiskCacheError.invalidEntry(destination)
            }
            exists = true
        } catch where isMissingCacheFile(error) {
            exists = false
        }
        if exists {
            _ = try FileManager.default.replaceItemAt(
                destination,
                withItemAt: temporary,
                options: .usingNewMetadataOnly,
            )
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
    }

    func remove(at url: URL) throws { try FileManager.default.removeItem(at: url) }
}

enum ImageDiskCacheError: Error {
    case invalidConfiguration
    case invalidDirectory(URL)
    case invalidMarker
    case invalidEntry(URL)
    case invalidMetadata(URL)
    case unavailable
    case recoveryFailed(operation: any Error, recovery: any Error)
}

func isMissingCacheFile(_ error: any Error) -> Bool {
    let error = error as NSError
    return (
        error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code),
    )
        || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT))
}
