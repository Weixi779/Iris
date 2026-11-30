//
//  ImageRequestTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/6.
//  Copyright © 2026 Iris. All rights reserved.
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
        #expect(request.pixelTarget == nil)
        #expect(request.displayScale == 1)
    }

    @Test("Original-size requests retain an explicit display scale")
    func originalSize() throws {
        let request = try ImageRequest(
            url: TestURL.value,
            displayScale: 3,
        )

        #expect(request.pixelTarget == nil)
        #expect(request.displayScale == 3)
    }

    @Test("A request retains its validated pixel target")
    func pixelTarget() throws {
        let pixelTarget = try PixelSize(width: 3, height: 5)
        let request = try ImageRequest(
            url: TestURL.value,
            pixelTarget: pixelTarget,
            displayScale: 2,
        )

        #expect(request.pixelTarget == pixelTarget)
    }

    @Test("Pixel dimensions must be positive")
    func invalidPixelSize() {
        #expect(throws: PixelSizeError.zeroDimension) {
            try PixelSize(width: 0, height: 1)
        }
        #expect(throws: PixelSizeError.zeroDimension) {
            try PixelSize(width: 1, height: 0)
        }
    }

    @Test("A non-positive or non-finite display scale is rejected")
    func invalidDisplayScale() {
        for displayScale in [CGFloat.zero, -1, .infinity, .nan] {
            #expect(throws: ImageRequestError.invalidDisplayScale) {
                try ImageRequest(
                    url: TestURL.value,
                    displayScale: displayScale,
                )
            }
        }
    }

    @Test("Decode identity includes pixel target and display scale")
    func decodeIdentity() throws {
        let encodedData = EncodedDataWorkIdentity()
        let base = try ImageRequest(
            url: TestURL.value,
            pixelTarget: PixelSize(width: 20, height: 20),
            displayScale: 2,
        )
        let same = try ImageRequest(
            url: URL(string: "https://other.test/image.png")!,
            pixelTarget: PixelSize(width: 20, height: 20),
            displayScale: 2,
        )
        let differentTarget = try ImageRequest(
            url: TestURL.value,
            pixelTarget: PixelSize(width: 40, height: 20),
            displayScale: 2,
        )
        let differentScale = try ImageRequest(
            url: TestURL.value,
            pixelTarget: PixelSize(width: 20, height: 20),
            displayScale: 3,
        )

        let identity = DecodeWorkIdentity(
            encodedData: encodedData,
            pixelTarget: base.pixelTarget,
            displayScale: base.displayScale,
        )
        #expect(
            identity
                == DecodeWorkIdentity(
                    encodedData: encodedData,
                    pixelTarget: same.pixelTarget,
                    displayScale: same.displayScale,
                ),
        )
        #expect(
            identity
                != DecodeWorkIdentity(
                    encodedData: encodedData,
                    pixelTarget: differentTarget.pixelTarget,
                    displayScale: differentTarget.displayScale,
                ),
        )
        #expect(
            identity
                != DecodeWorkIdentity(
                    encodedData: encodedData,
                    pixelTarget: differentScale.pixelTarget,
                    displayScale: differentScale.displayScale,
                ),
        )
        #expect(
            identity
                != DecodeWorkIdentity(
                    encodedData: EncodedDataWorkIdentity(),
                    pixelTarget: base.pixelTarget,
                    displayScale: base.displayScale,
                ),
        )
    }
}

private enum TestURL {
    static let value = URL(string: "https://example.test/image.png")!
}
