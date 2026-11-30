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

        #expect(NetworkRequest.Identity(first) == NetworkRequest.Identity(same))
        #expect(NetworkRequest.Identity(first) != NetworkRequest.Identity(differentQuery))
        #expect(
            NetworkRequest.Identity(first) != NetworkRequest.Identity(differentCDNPath),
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
            NetworkRequest.Identity(FirstKey(rawValue: 7))
                == NetworkRequest.Identity(FirstKey(rawValue: 7)),
        )
        #expect(
            NetworkRequest.Identity(FirstKey(rawValue: 7))
                != NetworkRequest.Identity(FirstKey(rawValue: 8)),
        )
        #expect(
            NetworkRequest.Identity(FirstKey(rawValue: 7))
                != NetworkRequest.Identity(SecondKey(rawValue: 7)),
        )
    }

    @Test("Unique identities are stable when copied and distinct across calls")
    func uniqueIdentitySemantics() {
        let first = NetworkRequest.Identity.unique()
        let copy = first
        let second = NetworkRequest.Identity.unique()

        #expect(first == copy)
        #expect(first != second)
    }
}
