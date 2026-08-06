//
//  EncodedImageData.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

import Foundation

struct EncodedDataWorkIdentity: Hashable, Sendable {
    private let token: Token

    init() {
        token = Token()
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.token === rhs.token
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(token))
    }
}

private extension EncodedDataWorkIdentity {
    final class Token: Sendable {}
}

struct EncodedImageData: Sendable {
    let data: Data
    let workIdentity: EncodedDataWorkIdentity

    init(data: Data, workIdentity: EncodedDataWorkIdentity) {
        self.data = data
        self.workIdentity = workIdentity
    }
}
