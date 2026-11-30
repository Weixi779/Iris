//
//  NetworkImageRequestResolutionTests.swift
//  IrisPresentationTests
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics
import Foundation
import Iris
@testable import IrisPresentation
import Testing

@Suite("SwiftUI network image request resolution")
@MainActor
struct NetworkImageRequestResolutionTests {
    @Test("Changing processors changes presentation identity and explicit requests retain the chain")
    func processorIdentity() throws {
        let pipeline = ImagePipeline(networkProvider: IrisNetworkProvider())
        let url = try #require(URL(string: "https://example.test/processed.png"))
        let first = ImageProcessor(identifier: "test.first") { $0 }
        let second = ImageProcessor(identifier: "test.second") { $0 }
        let request = ImageRequest(url: url, processors: [first, second])
        let reversed = ImageRequest(url: url, processors: [second, first])
        let original = ImageRequest(url: url)
        let identity = PresentationLoadIdentity(pipeline: pipeline, request: request)

        #expect(identity != PresentationLoadIdentity(pipeline: pipeline, request: reversed))
        #expect(identity != PresentationLoadIdentity(pipeline: pipeline, request: original))
        #expect(identity == PresentationLoadIdentity(pipeline: pipeline, request: request))
        guard case let .resolved(resolved) = NetworkImageInput.request(request).resolve(displayScale: 3) else {
            Issue.record("An explicit processing request must remain resolved")
            return
        }
        #expect(resolved == request)
    }

    @Test("A URL target resolves with the SwiftUI environment scale")
    func urlIntent() throws {
        let url = try #require(URL(string: "https://example.test/swiftui.png"))

        let resolution = NetworkImageInput.url(
            url,
            target: CGSize(width: 20, height: 10),
        )
        .resolve(displayScale: 3)

        guard case let .resolved(request) = resolution else {
            Issue.record("A valid URL intent must resolve")
            return
        }
        let expectedPixelTarget = try PixelSize(width: 60, height: 30)
        #expect(request.url == url)
        #expect(request.pixelTarget == expectedPixelTarget)
        #expect(request.displayScale == 3)
    }

    @Test("A resolved request is never rewritten by the environment")
    func resolvedRequest() throws {
        let request = try ImageRequest(
            url: #require(URL(string: "https://example.test/resolved.png")),
            pixelTarget: PixelSize(width: 24, height: 16),
            displayScale: 2,
        )

        let resolution = NetworkImageInput.request(request)
            .resolve(displayScale: .nan)

        guard case let .resolved(resolved) = resolution else {
            Issue.record("An explicit request must remain resolved")
            return
        }
        #expect(resolved.url == request.url)
        #expect(resolved.pixelTarget == request.pixelTarget)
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

    @Test("An invalid point target becomes a deterministic failure")
    func invalidPointTarget() throws {
        let url = try #require(URL(string: "https://example.test/invalid.png"))
        let resolution = NetworkImageInput.url(
            url,
            target: CGSize(width: -1, height: 10),
        )
        .resolve(displayScale: 2)

        guard case let .failed(error) = resolution else {
            Issue.record("An invalid point target must fail resolution")
            return
        }
        #expect(error == .invalidTargetSize)
    }

    @Test("An overflowing point target fails during presentation resolution")
    func overflowingPointTarget() throws {
        let url = try #require(URL(string: "https://example.test/overflow.png"))
        let resolution = NetworkImageInput.url(
            url,
            target: CGSize(width: CGFloat(UInt64.max), height: 1),
        )
        .resolve(displayScale: 1)

        guard case let .failed(error) = resolution else {
            Issue.record("An overflowing target must fail resolution")
            return
        }
        #expect(error == .pixelDimensionsOverflow)
    }

    @Test("Equivalent point intents resolve to one canonical pixel target")
    func canonicalPixelTarget() throws {
        let url = try #require(URL(string: "https://example.test/canonical.png"))
        let first = NetworkImageInput.url(
            url,
            target: CGSize(width: 1.1, height: 2.1),
        )
        .resolve(displayScale: 2)
        let second = NetworkImageInput.url(
            url,
            target: CGSize(width: 1.4, height: 2.4),
        )
        .resolve(displayScale: 2)

        guard case let .resolved(firstRequest) = first,
              case let .resolved(secondRequest) = second
        else {
            Issue.record("Valid point targets must resolve")
            return
        }
        let expectedPixelTarget = try PixelSize(width: 3, height: 5)
        #expect(firstRequest.pixelTarget == expectedPixelTarget)
        #expect(firstRequest.pixelTarget == secondRequest.pixelTarget)
    }
}
