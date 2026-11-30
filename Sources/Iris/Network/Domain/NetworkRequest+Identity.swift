//
//  NetworkRequest+Identity.swift
//  Iris
//
//  Created by weixi on 2026/8/3.
//  Copyright © 2026 Iris. All rights reserved.
//

extension NetworkRequest {
    /// Equal identities allow one pipeline to share a response while any requested
    /// decoding of that resource is still active, including after transfer completes.
    ///
    /// The captured value is process-local. It is neither a persistent cache key
    /// nor a digest of a request. Equality includes both the value's concrete type
    /// and its value.
    public struct Identity: Hashable, Sendable {
        private let box: any IdentityBox

        public init<Value: Hashable & Sendable>(_ value: Value) {
            box = ValueBox(value)
        }

        /// Creates a new process-local identity which never compares equal to
        /// any identity produced by another call to this method.
        public static func unique() -> Self {
            Self(UniqueToken())
        }

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.box.isEqual(to: rhs.box)
        }

        public func hash(into hasher: inout Hasher) {
            box.hash(into: &hasher)
        }
    }
}

private protocol IdentityBox: Sendable {
    func isEqual(to other: any IdentityBox) -> Bool
    func hash(into hasher: inout Hasher)
}

private struct ValueBox<Value: Hashable & Sendable>: IdentityBox {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }

    func isEqual(to other: any IdentityBox) -> Bool {
        guard let other = other as? Self else {
            return false
        }
        return value == other.value
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(Value.self))
        hasher.combine(value)
    }
}

private final class UniqueToken: Hashable, Sendable {
    static func == (lhs: UniqueToken, rhs: UniqueToken) -> Bool {
        lhs === rhs
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}
