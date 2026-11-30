//
//  DefaultImageMemoryStore.swift
//  Iris
//
//  Created by weixi on 2026/9/12.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import Iris

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

final class DefaultImageMemoryStore: ImageStoring, @unchecked Sendable {
    private struct Entry: Sendable {
        let image: PlatformImage
        let byteCost: Int
    }

    private let byteLimit: Int
    private let lock = NSLock()
    private var entries: [ImageCacheKey<String>: Entry] = [:]
    private var recency = CacheRecency<ImageCacheKey<String>>()
    private var usage = 0

    init(byteLimit: Int) {
        self.byteLimit = byteLimit
    }

    func value(for key: ImageCacheKey<String>) -> PlatformImage? {
        lock.withLock {
            guard let entry = entries[key] else { return nil }
            recency.touch(key)
            return entry.image
        }
    }

    func insert(_ image: PlatformImage, for key: ImageCacheKey<String>) {
        guard let byteCost = Self.bitmapCost(of: image), byteCost > 0,
              byteCost <= byteLimit else { return }
        let retired = lock.withLock {
            var retired: [Entry] = []
            if let previous = entries.removeValue(forKey: key) {
                usage -= previous.byteCost
                recency.remove(key)
                retired.append(previous)
            }
            while usage > byteLimit - byteCost, let oldest = recency.oldest {
                let victim = entries.removeValue(forKey: oldest)!
                recency.remove(oldest)
                usage -= victim.byteCost
                retired.append(victim)
            }
            entries[key] = Entry(image: image, byteCost: byteCost)
            recency.touch(key)
            usage += byteCost
            return retired
        }
        // Release images after unlocking, including custom image subclasses.
        withExtendedLifetime(retired) {}
    }

    func removeValue(for key: ImageCacheKey<String>) {
        let retired = lock.withLock {
            let entry = entries.removeValue(forKey: key)
            recency.remove(key)
            usage -= entry?.byteCost ?? 0
            return entry
        }
        withExtendedLifetime(retired) {}
    }

    func removeAll() {
        let retired = lock.withLock {
            let retired = entries
            entries = [:]
            recency = CacheRecency()
            usage = 0
            return retired
        }
        withExtendedLifetime(retired) {}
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
