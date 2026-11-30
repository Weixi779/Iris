//
//  ImageDataCacheFailure.swift
//  Iris
//
//  Created by weixi on 2026/9/12.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import OSLog

/// A backing-store failure observed during image loading.
public struct ImageDataCacheFailure: Sendable {
    public enum Operation: String, Sendable {
        case read
        case write
    }

    public let operation: Operation

    /// The URL of the request executing the shared cache operation.
    public let url: URL

    /// The original error reported by the backing store.
    public let error: any Error

    static func log(_ failure: Self) {
        logger.error(
            "Image data cache \(failure.operation.rawValue, privacy: .public) failed for \(failure.url.absoluteString): \(String(describing: failure.error))",
        )
    }

    private static let logger = Logger(
        subsystem: "dev.weixi.Iris",
        category: "ImageDataCache",
    )
}
