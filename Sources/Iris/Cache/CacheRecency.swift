//
//  CacheRecency.swift
//  Iris
//
//  Created by weixi on 2026/9/12.
//  Copyright © 2026 Iris. All rights reserved.
//

/// A value-owned linked order. Callers provide synchronization and own values.
package struct CacheRecency<Key: Hashable> {
    private struct Link {
        var previous: Key?
        var next: Key?
    }

    private var links: [Key: Link] = [:]
    package private(set) var oldest: Key?
    private var newest: Key?

    package init() {}

    package func next(after key: Key) -> Key? { links[key]?.next }

    package mutating func touch(_ key: Key) {
        guard newest != key else { return }
        remove(key)
        links[key] = Link(previous: newest, next: nil)
        if let newest { links[newest]?.next = key }
        else { oldest = key }
        newest = key
    }

    package mutating func remove(_ key: Key) {
        guard let link = links.removeValue(forKey: key) else { return }
        if let previous = link.previous { links[previous]?.next = link.next }
        else { oldest = link.next }
        if let next = link.next { links[next]?.previous = link.previous }
        else { newest = link.previous }
    }
}
