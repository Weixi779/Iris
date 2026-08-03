//
//  ImageNetworkRequestIdentity.swift
//  Iris
//
//  Created by weixi on 2026/8/3.
//

/// The identity of one safely shareable in-flight network operation.
///
/// The captured value is process-local. It is neither a persistent cache key
/// nor a digest of a request. Equality includes both the value's concrete type
/// and its value.
public struct ImageNetworkRequestIdentity: Hashable, Sendable {
    private let box: any RequestIdentityBox

    public init<Value: Hashable & Sendable>(_ value: Value) {
        box = ConcreteRequestIdentityBox(value)
    }

    /// Creates a new process-local identity which never compares equal to
    /// any identity produced by another call to this method.
    public static func unique() -> Self {
        ImageNetworkRequestIdentity(UniqueRequestIdentityToken())
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.box.isEqual(to: rhs.box)
    }

    public func hash(into hasher: inout Hasher) {
        box.hash(into: &hasher)
    }
}

private protocol RequestIdentityBox: Sendable {
    func isEqual(to other: any RequestIdentityBox) -> Bool
    func hash(into hasher: inout Hasher)
}

private struct ConcreteRequestIdentityBox<Value: Hashable & Sendable>: RequestIdentityBox {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }

    func isEqual(to other: any RequestIdentityBox) -> Bool {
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

private final class UniqueRequestIdentityToken: Hashable, @unchecked Sendable {
    static func == (lhs: UniqueRequestIdentityToken, rhs: UniqueRequestIdentityToken) -> Bool {
        lhs === rhs
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}
