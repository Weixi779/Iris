//
//  ImageRequestTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/6.
//

import CoreGraphics
import Foundation
@testable import Iris
import Testing

@Suite("Image request")
struct ImageRequestTests {
    @Test("URL convenience requests original pixels represented at 1x")
    func originalAt1xConvenience() {
        let request = ImageRequest(url: TestURL.value)

        #expect(request.url == TestURL.value)
        #expect(request.target == nil)
        #expect(request.displayScale == 1)
        #expect(request.outputGeometry == .originalAt1x)
    }

    @Test("Original-size requests retain an explicit display scale")
    func originalSize() throws {
        let request = try ImageRequest(
            url: TestURL.value,
            target: nil,
            displayScale: 3
        )

        #expect(request.target == nil)
        #expect(request.displayScale == 3)
        #expect(request.outputGeometry.pixelTarget == nil)
    }

    @Test("Target points resolve to an upward-rounded pixel boundary")
    func pixelTarget() throws {
        let request = try ImageRequest(
            url: TestURL.value,
            target: CGSize(width: 1.1, height: 2.1),
            displayScale: 2
        )

        #expect(
            request.outputGeometry.pixelTarget
                == ResolvedPixelTarget(width: 3, height: 5)
        )
    }

    @Test("A non-positive or non-finite target is rejected")
    func invalidTarget() {
        for target in [
            CGSize(width: 0, height: 1),
            CGSize(width: -1, height: 1),
            CGSize(width: CGFloat.infinity, height: 1),
            CGSize(width: CGFloat.nan, height: 1),
            CGSize(width: 1, height: 0),
        ] {
            #expect(throws: ImageRequestError.invalidTargetSize) {
                try ImageRequest(
                    url: TestURL.value,
                    target: target,
                    displayScale: 1
                )
            }
        }
    }

    @Test("A non-positive or non-finite display scale is rejected")
    func invalidDisplayScale() {
        for displayScale in [CGFloat.zero, -1, .infinity, .nan] {
            #expect(throws: ImageRequestError.invalidDisplayScale) {
                try ImageRequest(
                    url: TestURL.value,
                    displayScale: displayScale
                )
            }
        }
    }

    @Test("Target pixel dimensions must remain representable")
    func pixelOverflow() {
        #expect(throws: ImageRequestError.pixelDimensionsOverflow) {
            try ImageRequest(
                url: TestURL.value,
                target: CGSize(width: CGFloat(UInt64.max), height: 1),
                displayScale: 1
            )
        }
    }

    @Test("Decode identity includes target and display scale")
    func decodeIdentity() throws {
        let encodedData = EncodedDataWorkIdentity()
        let base = try ImageRequest(
            url: TestURL.value,
            target: CGSize(width: 10, height: 10),
            displayScale: 2
        )
        let same = try ImageRequest(
            url: URL(string: "https://other.test/image.png")!,
            target: CGSize(width: 10, height: 10),
            displayScale: 2
        )
        let differentTarget = try ImageRequest(
            url: TestURL.value,
            target: CGSize(width: 20, height: 10),
            displayScale: 2
        )
        let differentScale = try ImageRequest(
            url: TestURL.value,
            target: CGSize(width: 10, height: 10),
            displayScale: 3
        )

        let identity = DecodeWorkIdentity(
            encodedData: encodedData,
            outputGeometry: base.outputGeometry
        )
        #expect(
            identity
                == DecodeWorkIdentity(
                    encodedData: encodedData,
                    outputGeometry: same.outputGeometry
                )
        )
        #expect(
            identity
                != DecodeWorkIdentity(
                    encodedData: encodedData,
                    outputGeometry: differentTarget.outputGeometry
                )
        )
        #expect(
            identity
                != DecodeWorkIdentity(
                    encodedData: encodedData,
                    outputGeometry: differentScale.outputGeometry
                )
        )
        #expect(
            identity
                != DecodeWorkIdentity(
                    encodedData: EncodedDataWorkIdentity(),
                    outputGeometry: base.outputGeometry
                )
        )
    }
}

private enum TestURL {
    static let value = URL(string: "https://example.test/image.png")!
}
