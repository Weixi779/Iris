//
//  CacheAccessIdentityTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/9.
//  Copyright © 2026 Iris. All rights reserved.
//

@testable import Iris
import Testing

@Suite("Cache access identity")
struct CacheAccessIdentityTests {
    private struct FirstKey: Hashable, Sendable {
        let value: Int
    }

    private struct SecondKey: Hashable, Sendable {
        let value: Int
    }

    @Test("Image identity includes endpoint, concrete key type, and value")
    func imageIdentity() {
        let endpoint = CacheEndpointScope()
        let otherEndpoint = CacheEndpointScope()
        let identity = ImageCacheAccessIdentity(
            endpoint: endpoint,
            key: FirstKey(value: 7),
        )

        #expect(
            identity
                == ImageCacheAccessIdentity(
                    endpoint: endpoint,
                    key: FirstKey(value: 7),
                ),
        )
        #expect(
            identity
                != ImageCacheAccessIdentity(
                    endpoint: endpoint,
                    key: FirstKey(value: 8),
                ),
        )
        #expect(
            identity
                != ImageCacheAccessIdentity(
                    endpoint: endpoint,
                    key: SecondKey(value: 7),
                ),
        )
        #expect(
            identity
                != ImageCacheAccessIdentity(
                    endpoint: otherEndpoint,
                    key: FirstKey(value: 7),
                ),
        )
    }

    @Test("Data identity includes endpoint, concrete key type, and value")
    func dataIdentity() {
        let endpoint = CacheEndpointScope()
        let otherEndpoint = CacheEndpointScope()
        let identity = ImageDataCacheAccessIdentity(
            endpoint: endpoint,
            key: FirstKey(value: 7),
        )

        #expect(
            identity
                == ImageDataCacheAccessIdentity(
                    endpoint: endpoint,
                    key: FirstKey(value: 7),
                ),
        )
        #expect(
            identity
                != ImageDataCacheAccessIdentity(
                    endpoint: endpoint,
                    key: SecondKey(value: 7),
                ),
        )
        #expect(
            identity
                != ImageDataCacheAccessIdentity(
                    endpoint: otherEndpoint,
                    key: FirstKey(value: 7),
                ),
        )
    }
}
