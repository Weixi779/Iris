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
    private let memory: ImageMemoryBudget?
    private let state = Mutex(State())

    init(byteLimit: Int, memory: ImageMemoryBudget? = nil) {
        self.byteLimit = byteLimit
        self.memory = memory
    }

    func value(for key: ImageCacheKey<String>) -> ImageContainer? {
        state.withLock { state in
            guard let entry = state.entries[key] else { return nil }
            state.recency.touch(key)
            return entry.container
        }
    }

    func insert(_ container: ImageContainer, for key: ImageCacheKey<String>) {
        insert(container, for: key, generation: memory?.writeGeneration)
    }

    func insert(_ container: ImageContainer, for key: ImageCacheKey<String>, generation: UInt64?) {
        guard let byteCost = Self.byteCost(of: container),
              byteCost <= byteLimit else { return }
        let retired = state.withLock { state -> [Entry] in
            guard memory?.allowsWrite(generation) ?? true else { return [] }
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
        guard let bitmapCost = container.image.rasterByteCount, bitmapCost > 0 else { return nil }
        guard let animation = container.animation else { return bitmapCost }
        guard let animationCost = animation.estimatedRetainedByteCount else { return nil }

        let (total, overflow) = bitmapCost.addingReportingOverflow(animationCost)
        return overflow ? nil : total
    }
}
