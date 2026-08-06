//
//  ImageDecodeRecipeIdentity.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

/// The identity of one safely shareable decode recipe.
///
/// The captured value is process-local. It is neither a persistent image-cache
/// key nor a digest of encoded data. Equality includes both the value's
/// concrete type and its value.
public struct ImageDecodeRecipeIdentity: Hashable, Sendable {
    private let box: any DecodeRecipeIdentityBox

    public init<Value: Hashable & Sendable>(_ value: Value) {
        box = ConcreteDecodeRecipeIdentityBox(value)
    }

    /// Creates a recipe identity that never joins work created by another call.
    public static func unique() -> Self {
        ImageDecodeRecipeIdentity(UniqueDecodeRecipeIdentityToken())
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.box.isEqual(to: rhs.box)
    }

    public func hash(into hasher: inout Hasher) {
        box.hash(into: &hasher)
    }
}

private protocol DecodeRecipeIdentityBox: Sendable {
    func isEqual(to other: any DecodeRecipeIdentityBox) -> Bool
    func hash(into hasher: inout Hasher)
}

private struct ConcreteDecodeRecipeIdentityBox<Value: Hashable & Sendable>:
    DecodeRecipeIdentityBox {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }

    func isEqual(to other: any DecodeRecipeIdentityBox) -> Bool {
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

private final class UniqueDecodeRecipeIdentityToken: Hashable, @unchecked Sendable {
    static func == (
        lhs: UniqueDecodeRecipeIdentityToken,
        rhs: UniqueDecodeRecipeIdentityToken
    ) -> Bool {
        lhs === rhs
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

struct DecodeWorkIdentity: Hashable, Sendable {
    let encodedData: EncodedDataWorkIdentity
    let recipe: ImageDecodeRecipeIdentity
}
