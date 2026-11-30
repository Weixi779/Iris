//
//  ImagePipeline+Prefetch.swift
//  Iris
//
//  Created by weixi on 2026/9/12.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

public struct ImagePrefetchResult: Sendable {
    public let request: ImageRequest

    /// Success means the load completed. Cache admission and continued
    /// residency depend on the configured stores; no image is retained here.
    public let result: Result<Void, any Error>
}

public enum ImagePrefetchError: Error, Equatable, Sendable {
    case invalidMaxConcurrentRequestCount
}

public extension ImagePipeline {
    /// Warms configured caches using the same load path as visible requests.
    ///
    /// Equal requests are deduplicated within this batch. Results preserve
    /// first-occurrence order. One image's failure does not stop the others.
    /// Cancelling the calling task stops scheduling and cancels this batch's
    /// consumers; other consumers of shared work remain active.
    ///
    /// The limit applies to this batch's active loads, not all Pipeline work.
    /// This prefetches decoded/processed images and encoded bytes where their
    /// caches are configured. Animated results only admit encoded bytes.
    func prefetch(
        _ requests: [ImageRequest],
        maxConcurrentRequestCount: Int = 2,
    ) async throws -> [ImagePrefetchResult] {
        try Task.checkCancellation()
        guard maxConcurrentRequestCount > 0 else {
            throw ImagePrefetchError.invalidMaxConcurrentRequestCount
        }
        var seen = Set<ImageRequest>()
        let requests = requests.filter { seen.insert($0).inserted }
        return try await withThrowingTaskGroup(of: (Int, ImagePrefetchResult).self) { group in
            var next = 0
            var results = [ImagePrefetchResult?](repeating: nil, count: requests.count)
            func schedule(_ index: Int) {
                let request = requests[index]
                group.addTask(priority: .utility) {
                    let result = try await self.prefetchResult(for: request)
                    return (index, result)
                }
            }
            while next < min(maxConcurrentRequestCount, requests.count) {
                try Task.checkCancellation()
                schedule(next)
                next += 1
            }
            while let (index, result) = try await group.next() {
                try Task.checkCancellation()
                results[index] = result
                if next < requests.count {
                    schedule(next)
                    next += 1
                }
            }
            try Task.checkCancellation()
            return results.compactMap { $0 }
        }
    }

    private func prefetchResult(for request: ImageRequest) async throws -> ImagePrefetchResult {
        let result: Result<Void, any Error>
        do {
            _ = try await image(for: request)
            result = .success(())
        } catch {
            try Task.checkCancellation()
            result = .failure(error)
        }
        try Task.checkCancellation()
        return ImagePrefetchResult(request: request, result: result)
    }
}
