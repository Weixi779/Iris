//
//  NetworkImageRequestResolutionTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/10.
//

import CoreGraphics
import Foundation
import Iris
@testable import IrisPresentation
import Testing

@Suite("SwiftUI network image request resolution")
@MainActor
struct NetworkImageRequestResolutionTests {
    @Test("A URL target resolves with the SwiftUI environment scale")
    func urlIntent() throws {
        let url = try #require(URL(string: "https://example.test/swiftui.png"))

        let resolution = NetworkImageInput.url(
            url,
            target: CGSize(width: 20, height: 10)
        )
        .resolve(displayScale: 3)

        guard case let .resolved(request) = resolution else {
            Issue.record("A valid URL intent must resolve")
            return
        }
        #expect(request.url == url)
        #expect(request.target == CGSize(width: 20, height: 10))
        #expect(request.displayScale == 3)
    }

    @Test("A resolved request is never rewritten by the environment")
    func resolvedRequest() throws {
        let request = try ImageRequest(
            url: #require(URL(string: "https://example.test/resolved.png")),
            target: CGSize(width: 12, height: 8),
            displayScale: 2
        )

        let resolution = NetworkImageInput.request(request)
            .resolve(displayScale: .nan)

        guard case let .resolved(resolved) = resolution else {
            Issue.record("An explicit request must remain resolved")
            return
        }
        #expect(resolved.url == request.url)
        #expect(resolved.target == request.target)
        #expect(resolved.displayScale == 2)
    }

    @Test("An invalid environment scale defers URL loading")
    func deferredScale() throws {
        let url = try #require(URL(string: "https://example.test/deferred.png"))
        let resolution = NetworkImageInput.url(url, target: nil)
            .resolve(displayScale: 0)

        guard case .deferred = resolution else {
            Issue.record("An invalid environment scale must defer loading")
            return
        }
    }

    @Test("Invalid URL geometry becomes a deterministic failure")
    func invalidGeometry() throws {
        let url = try #require(URL(string: "https://example.test/invalid.png"))
        let resolution = NetworkImageInput.url(
            url,
            target: CGSize(width: -1, height: 10)
        )
        .resolve(displayScale: 2)

        guard case let .failed(error) = resolution else {
            Issue.record("Invalid target geometry must fail resolution")
            return
        }
        #expect(error == .invalidTargetSize)
    }
}
