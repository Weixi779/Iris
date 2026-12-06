//
//  DefaultImageMemoryStore.swift
//  Iris
//
//  Created by weixi on 2026/9/12.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import Iris
import Synchronization

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

final class DefaultImageMemoryStore: ImageStoring {
    private struct Entry: Sendable {
        let container: ImageContainer
        let byteCost: Int
    }

    private struct State {
        var entries: [ImageCacheKey<String>: Entry] = [:]
        var recency = CacheRecency<ImageCacheKey<String>>()
        var usage = 0
    }

    private let byteLimit: Int
    private let state = Mutex(State())

    init(byteLimit: Int) {
        self.byteLimit = byteLimit
    }

    func value(for key: ImageCacheKey<String>) -> ImageContainer? {
        state.withLock { state in
            guard let entry = state.entries[key] else { return nil }
            state.recency.touch(key)
            return entry.container
        }
    }

    func insert(_ container: ImageContainer, for key: ImageCacheKey<String>) {
        guard let byteCost = Self.byteCost(of: container),
              byteCost <= byteLimit else { return }
        let retired = state.withLock { state in
            var retired: [Entry] = []
            if let previous = state.entries.removeValue(forKey: key) {
                state.usage -= previous.byteCost
                state.recency.remove(key)
                retired.append(previous)
            }
            while state.usage > byteLimit - byteCost, let oldest = state.recency.oldest {
                let victim = state.entries.removeValue(forKey: oldest)!
                state.recency.remove(oldest)
                state.usage -= victim.byteCost
                retired.append(victim)
            }
            state.entries[key] = Entry(container: container, byteCost: byteCost)
            state.recency.touch(key)
            state.usage += byteCost
            return retired
        }
        // Release images after unlocking, including custom image subclasses.
        withExtendedLifetime(retired) {}
    }

    func removeValue(for key: ImageCacheKey<String>) {
        let retired = state.withLock { state in
            let entry = state.entries.removeValue(forKey: key)
            state.recency.remove(key)
            state.usage -= entry?.byteCost ?? 0
            return entry
        }
        withExtendedLifetime(retired) {}
    }

    func removeAll() {
        let retired = state.withLock { state in
            let retired = state.entries
            state = State()
            return retired
        }
        withExtendedLifetime(retired) {}
    }

    private static func byteCost(of container: ImageContainer) -> Int? {
        guard let bitmapCost = bitmapCost(of: container.image), bitmapCost > 0 else { return nil }
        guard case let .animated(source) = container.animation else { return bitmapCost }
        guard let sourceCost = source.estimatedRetainedByteCount else { return nil }

        let (total, overflow) = bitmapCost.addingReportingOverflow(sourceCost)
        return overflow ? nil : total
    }

    private static func bitmapCost(of image: PlatformImage) -> Int? {
        #if canImport(UIKit)
        guard let bitmap = image.cgImage else { return nil }
        let (cost, overflow) = bitmap.bytesPerRow.multipliedReportingOverflow(by: bitmap.height)
        return overflow ? nil : cost
        #elseif canImport(AppKit)
        let representations = image.representations
        guard !representations.isEmpty else { return nil }
        // AppKit can retain a CGImage in a representation other than
        // NSBitmapImageRep. Resolve a single raster representation through
        // the public CGImage API without depending on its concrete class.
        if representations.count == 1,
           let representation = representations.first,
           !(representation is NSBitmapImageRep) {
            guard representation.pixelsWide > 0, representation.pixelsHigh > 0,
                  let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { return nil }
            let (cost, overflow) = bitmap.bytesPerRow.multipliedReportingOverflow(by: bitmap.height)
            return overflow ? nil : cost
        }
        var total = 0
        for representation in representations {
            guard let bitmap = representation as? NSBitmapImageRep else { return nil }
            let (planeCost, planeOverflow) = bitmap.bytesPerRow.multipliedReportingOverflow(
                by: bitmap.pixelsHigh,
            )
            let (cost, costOverflow) = planeCost.multipliedReportingOverflow(
                by: bitmap.isPlanar ? bitmap.samplesPerPixel : 1,
            )
            let (sum, sumOverflow) = total.addingReportingOverflow(cost)
            guard !planeOverflow, !costOverflow, !sumOverflow, cost > 0 else { return nil }
            total = sum
        }
        return total
        #endif
    }
}
