//
//  RequestIdentityTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/3.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import Testing

@testable import Iris

@Suite("Request identity")
struct RequestIdentityTests {
    @Test("Complete URLs form request identity")
    func urlIdentityIncludesQueryAndCDNPath() throws {
        let first = try #require(
            URL(string: "https://cdn.example.com/image@200x200.png?quality=80"),
        )
        let same = try #require(
            URL(string: "https://cdn.example.com/image@200x200.png?quality=80"),
        )
        let differentQuery = try #require(
            URL(string: "https://cdn.example.com/image@200x200.png?quality=90"),
        )
        let differentCDNPath = try #require(
            URL(string: "https://cdn.example.com/image@400x400.png?quality=80"),
        )

        #expect(ImageNetworkRequestIdentity(first) == ImageNetworkRequestIdentity(same))
        #expect(ImageNetworkRequestIdentity(first) != ImageNetworkRequestIdentity(differentQuery))
        #expect(
            ImageNetworkRequestIdentity(first) != ImageNetworkRequestIdentity(differentCDNPath),
        )
    }

    @Test("Erased identity compares both concrete type and value")
    func identityPreservesDynamicType() {
        struct FirstKey: Hashable, Sendable {
            let rawValue: Int
        }
        struct SecondKey: Hashable, Sendable {
            let rawValue: Int
        }

        #expect(
            ImageNetworkRequestIdentity(FirstKey(rawValue: 7))
                == ImageNetworkRequestIdentity(FirstKey(rawValue: 7)),
        )
        #expect(
            ImageNetworkRequestIdentity(FirstKey(rawValue: 7))
                != ImageNetworkRequestIdentity(FirstKey(rawValue: 8)),
        )
        #expect(
            ImageNetworkRequestIdentity(FirstKey(rawValue: 7))
                != ImageNetworkRequestIdentity(SecondKey(rawValue: 7)),
        )
    }

    @Test("Unique identities are stable when copied and distinct across calls")
    func uniqueIdentitySemantics() {
        let first = ImageNetworkRequestIdentity.unique()
        let copy = first
        let second = ImageNetworkRequestIdentity.unique()

        #expect(first == copy)
        #expect(first != second)
    }
}
