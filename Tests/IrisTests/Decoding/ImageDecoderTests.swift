//
//  ImageDecoderTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/2.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics
import Foundation
@testable import Iris
import IrisTestSupport
import Testing
import UniformTypeIdentifiers

// ImageIO and CGImageDestination use shared native codec resources. Keeping
// each integration suite serial avoids turning the test runner's synthetic
// fan-out into an unbounded decoder stress test.
@Suite("Image decoder", .serialized)
struct ImageDecoderTests {
    @Test("Random bytes are not claimed")
    func unsupportedData() async throws {
        let result = try await ImageDecoder().decode(
            Data("not-an-image".utf8),
            pixelTarget: nil,
            displayScale: 1,
        )

        #expect(result == nil)
    }

    @Test("A damaged runtime-supported PNG is a claimed failure")
    func damagedPNG() async throws {
        let data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        do {
            _ = try await ImageDecoder().decode(
                data,
                pixelTarget: nil,
                displayScale: 1,
            )
            Issue.record("Expected corrupted data")
        } catch let error as ImageDecodingError {
            #expect(error == .corruptedData)
        }
    }

    @Test("A static image preserves its source pixel dimensions")
    func originalSize() async throws {
        let data = try TestImageFactory.encodedImage(width: 8, height: 4)
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )

        #expect(try TestImageFactory.pixelSize(of: container.image) == CGSize(width: 8, height: 4))
        if case .poster = container.animation {
            // Expected.
        } else {
            Issue.record("Expected a static result")
        }
    }

    @Test("Original-size decoding still applies the explicit display scale")
    func originalSizeDisplayScale() async throws {
        let data = try TestImageFactory.encodedImage(width: 8, height: 4)
        let container = try await decodedContainer(
            ImageDecoder().decode(
                data,
                pixelTarget: nil,
                displayScale: 2,
            ),
        )

        #expect(
            try TestImageFactory.pixelSize(of: container.image)
                == CGSize(width: 8, height: 4),
        )
        #expect(
            TestImageFactory.logicalSize(of: container.image)
                == CGSize(width: 4, height: 2),
        )
    }

    @Test("Multiple TIFF pages are not mistaken for animation frames")
    func multiPageTIFF() async throws {
        let data = try TestImageFactory.multiPageTIFF()
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )

        if case .poster = container.animation {
            // Expected.
        } else {
            Issue.record("Expected a multi-page document to use its first page")
        }
    }

    @Test(
        "Unsupported ImageIO animation formats are not treated as posters",
        arguments: ["public.png", "org.webmproject.webp", "public.heics", "public.avis"],
    )
    func unsupportedAnimationType(typeIdentifier: String) {
        #expect(
            ImageFormatProbe.animationKind(
                typeIdentifier: typeIdentifier,
                frameCount: 2,
            ) == .unsupported,
        )
    }

    @Test("Pixel-target downsampling preserves aspect ratio and platform scale")
    func sizeDownsample() async throws {
        let data = try TestImageFactory.encodedImage(width: 8, height: 4)
        let container = try await decodedContainer(
            ImageDecoder().decode(
                data,
                pixelTarget: PixelSize(width: 2, height: 2),
                displayScale: 2,
            ),
        )

        #expect(try TestImageFactory.pixelSize(of: container.image) == CGSize(width: 2, height: 1))
        #expect(TestImageFactory.logicalSize(of: container.image) == CGSize(width: 1, height: 0.5))
    }

    @Test("A pixel target does not upscale")
    func noUpscale() async throws {
        let data = try TestImageFactory.encodedImage(width: 4, height: 2)
        let container = try await decodedContainer(
            ImageDecoder().decode(
                data,
                pixelTarget: PixelSize(width: 200, height: 200),
                displayScale: 2,
            ),
        )

        #expect(try TestImageFactory.pixelSize(of: container.image) == CGSize(width: 4, height: 2))
        #expect(TestImageFactory.logicalSize(of: container.image) == CGSize(width: 2, height: 1))
    }

    @Test("Orientation is applied before the platform image is built")
    func orientation() async throws {
        let data = try TestImageFactory.encodedImage(
            width: 4,
            height: 2,
            type: .jpeg,
            orientation: 6,
        )
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )

        #expect(try TestImageFactory.pixelSize(of: container.image) == CGSize(width: 2, height: 4))
    }

    @Test("Orientation is resolved before a non-square pixel target")
    func orientedSize() async throws {
        let data = try TestImageFactory.encodedImage(
            width: 6,
            height: 2,
            type: .jpeg,
            orientation: 6,
        )
        let container = try await decodedContainer(
            ImageDecoder().decode(
                data,
                pixelTarget: PixelSize(width: 2, height: 3),
                displayScale: 1,
            ),
        )

        #expect(try TestImageFactory.pixelSize(of: container.image) == CGSize(width: 1, height: 3))
    }

    @Test("Pixel admission accepts the exact limit and rejects one pixel below it")
    func pixelAdmissionBoundary() async throws {
        let data = try TestImageFactory.encodedImage(width: 4, height: 2)
        let accepted = try ImageDecoderConfiguration(maximumOutputPixelCount: 8)
        let rejected = try ImageDecoderConfiguration(maximumOutputPixelCount: 7)

        _ = try await ImageDecoder(configuration: accepted).decode(
            data,
            pixelTarget: nil,
            displayScale: 1,
        )
        do {
            _ = try await ImageDecoder(configuration: rejected).decode(
                data,
                pixelTarget: nil,
                displayScale: 1,
            )
            Issue.record("Expected pixel admission rejection")
        } catch let error as ImageDecodingError {
            #expect(
                error == .resourceLimitExceeded(
                    maximumPixelCount: 7,
                    requestedPixelCount: 8,
                ),
            )
        }
    }

    @Test("Display scale does not change original-size pixel admission")
    func originalSizeScaleAdmission() async throws {
        let data = try TestImageFactory.encodedImage(width: 4, height: 2)
        let configuration = try ImageDecoderConfiguration(
            maximumOutputPixelCount: 8,
        )

        let container = try await decodedContainer(
            ImageDecoder(configuration: configuration).decode(
                data,
                pixelTarget: nil,
                displayScale: 3,
            ),
        )

        #expect(
            try TestImageFactory.pixelSize(of: container.image)
                == CGSize(width: 4, height: 2),
        )
        #expect(
            TestImageFactory.logicalSize(of: container.image)
                == CGSize(width: 4.0 / 3.0, height: 2.0 / 3.0),
        )
    }

    @Test("Direct decoder calls reject an invalid display scale")
    func invalidDisplayScale() async throws {
        let data = try TestImageFactory.encodedImage(width: 1, height: 1)

        await #expect(throws: ImageDecodingError.invalidDisplayScale) {
            _ = try await ImageDecoder().decode(
                data,
                pixelTarget: nil,
                displayScale: .nan,
            )
        }
    }

    @Test("A large source with a safe pixel target is admitted by output size")
    func sizeAdmission() async throws {
        let data = try TestImageFactory.encodedImage(width: 16, height: 8)
        let configuration = try ImageDecoderConfiguration(
            maximumOutputPixelCount: 8,
        )
        let container = try await decodedContainer(
            ImageDecoder(configuration: configuration).decode(
                data,
                pixelTarget: PixelSize(width: 4, height: 2),
                displayScale: 1,
            ),
        )
        #expect(try TestImageFactory.pixelSize(of: container.image) == CGSize(width: 4, height: 2))
    }

    @Test("A valid configuration preserves both resource limits")
    func validConfiguration() throws(ImageDecoderConfigurationError) {
        // Keep this test boundary typed so widening the public initializer back
        // to throws(any Error) becomes a compile-time failure.
        let configuration = try ImageDecoderConfiguration(
            maximumOutputPixelCount: 128,
            maximumAnimationFrameCount: 16,
        )

        #expect(configuration.maximumOutputPixelCount == 128)
        #expect(configuration.maximumAnimationFrameCount == 16)
    }

    @Test("A zero pixel policy reports the public configuration error")
    func invalidConfiguration() {
        #expect(
            throws: ImageDecoderConfigurationError.invalidMaximumOutputPixelCount,
        ) {
            _ = try ImageDecoderConfiguration(maximumOutputPixelCount: 0)
        }
    }

    @Test(
        "A non-positive animation frame policy reports the public configuration error",
        arguments: [0, -1],
    )
    func invalidAnimationFrameConfiguration(_ maximumFrameCount: Int) {
        #expect(
            throws: ImageDecoderConfigurationError.invalidMaximumAnimationFrameCount,
        ) {
            _ = try ImageDecoderConfiguration(
                maximumAnimationFrameCount: maximumFrameCount,
            )
        }
    }

    @Test("Default animation frame policy is 4096 frames")
    func defaultAnimationFrameConfiguration() {
        #expect(
            ImageDecoderConfiguration.default.maximumAnimationFrameCount
                == 4_096,
        )
    }

    @Test("Output validation allows a safe undersized image")
    func undersizedOutput() throws {
        let pixelTarget = PixelSize(validWidth: 10, height: 5)
        try validateDecodedImageSize(
            PixelSize(validWidth: 4, height: 2),
            maximumDimension: 10,
            pixelTarget: pixelTarget,
            configuration: .default,
        )
    }

    @Test(
        "Output validation rejects either axis beyond ImageIO's scalar maximum",
        arguments: [
            PixelSize(validWidth: 11, height: 5),
            PixelSize(validWidth: 5, height: 11),
        ],
    )
    func scalarMaximum(actual: PixelSize) throws {
        #expect(throws: ImageDecodingError.unexpectedOutputDimensions) {
            try validateDecodedImageSize(
                actual,
                maximumDimension: 10,
                pixelTarget: nil,
                configuration: .default,
            )
        }
    }

    @Test("Output validation preserves the pixel target narrow-axis bound")
    func sizeNarrowAxis() throws {
        let pixelTarget = PixelSize(validWidth: 10, height: 4)
        #expect(throws: ImageDecodingError.unexpectedOutputDimensions) {
            try validateDecodedImageSize(
                PixelSize(validWidth: 5, height: 5),
                maximumDimension: 10,
                pixelTarget: pixelTarget,
                configuration: .default,
            )
        }
    }
}

@Suite("GIF animation decoding", .serialized)
struct GIFAnimationDecodingTests {
    @Test("GIF produces an animated source with decoded frames")
    func animatedContainer() async throws {
        let data = try TestImageFactory.animatedGIF(
            durations: [0.05, 0.2],
            rawLoopCount: 0,
        )
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )
        let source = try animatedSource(container.animation)

        #expect(source.frameCount == 2)
        #expect(
            source.frameDurations
                == [.milliseconds(50), .milliseconds(200)],
        )
        #expect(source.estimatedDecodedByteCount(at: 0) == 32)
        #expect(source.estimatedDecodedByteCount(at: 1) == 32)

        let session = source.makeSession()
        let first = try await session.frame(at: 0)
        let second = try await session.frame(at: 1)

        let firstPixel = try TestImageFactory.firstPixel(of: first.image)
        let secondPixel = try TestImageFactory.firstPixel(of: second.image)
        #expect(firstPixel.red > firstPixel.blue)
        #expect(secondPixel.blue > secondPixel.red)
    }

    @Test("GIF poster and lazy frames retain scale without a pixel target")
    func originalSizeDisplayScale() async throws {
        let data = try TestImageFactory.animatedGIF(width: 6, height: 3)
        let container = try await decodedContainer(
            ImageDecoder().decode(
                data,
                pixelTarget: nil,
                displayScale: 3,
            ),
        )
        let frame = try await animatedSource(container.animation)
            .makeSession()
            .frame(at: 1)

        #expect(
            try TestImageFactory.pixelSize(of: container.image)
                == CGSize(width: 6, height: 3),
        )
        #expect(
            TestImageFactory.logicalSize(of: container.image)
                == CGSize(width: 2, height: 1),
        )
        #expect(
            try TestImageFactory.pixelSize(of: frame.image)
                == CGSize(width: 6, height: 3),
        )
        #expect(
            TestImageFactory.logicalSize(of: frame.image)
                == CGSize(width: 2, height: 1),
        )
    }

    @Test(
        "GIF loop extension preserves additional-repeat semantics",
        arguments: [
            (Optional<UInt16>.none, ImageAnimationRepetition.finite(additionalRepeatCount: 0)),
            (.some(0), .infinite),
            (.some(1), .finite(additionalRepeatCount: 1)),
            (.some(2), .finite(additionalRepeatCount: 2)),
        ],
    )
    func repetition(
        rawLoopCount: UInt16?,
        expected: ImageAnimationRepetition,
    ) async throws {
        let data = try TestImageFactory.animatedGIF(rawLoopCount: rawLoopCount)
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )
        let source = try animatedSource(container.animation)

        #expect(source.repetition == expected)
    }

    @Test("Each consumer receives an independent session")
    func independentSessions() async throws {
        let data = try TestImageFactory.animatedGIF()
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )
        let source = try animatedSource(container.animation)
        let firstSession = source.makeSession()
        let secondSession = source.makeSession()

        async let first = firstSession.frame(at: 1)
        async let second = secondSession.frame(at: 0)
        let (firstFrame, secondFrame) = try await (first, second)

        let firstPixel = try TestImageFactory.firstPixel(of: firstFrame.image)
        let secondPixel = try TestImageFactory.firstPixel(of: secondFrame.image)
        #expect(firstPixel.blue > firstPixel.red)
        #expect(secondPixel.red > secondPixel.blue)
    }

    @Test("A session can decode a frame again after its cache entry is removed")
    func repeatedFrame() async throws {
        let data = try TestImageFactory.animatedGIF(
            durations: [0.05, 0.2],
        )
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )
        let session = try animatedSource(container.animation).makeSession()

        let first = try await session.frame(at: 0)
        _ = try await session.frame(at: 1)
        let repeated = try await session.frame(at: 0)

        let firstPixel = try TestImageFactory.firstPixel(of: first.image)
        let repeatedPixel = try TestImageFactory.firstPixel(of: repeated.image)
        #expect(firstPixel.red == repeatedPixel.red)
        #expect(firstPixel.blue == repeatedPixel.blue)
    }

    @Test("Overlapping requests on one session are actor-linearized")
    func overlappingFramesOnOneSession() async throws {
        let data = try TestImageFactory.animatedGIF()
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )
        let source = try animatedSource(container.animation)
        let session = source.makeSession()

        async let second = session.frame(at: 1)
        async let first = session.frame(at: 0)
        let (firstFrame, secondFrame) = try await (first, second)

        let firstPixel = try TestImageFactory.firstPixel(of: firstFrame.image)
        let secondPixel = try TestImageFactory.firstPixel(of: secondFrame.image)
        #expect(firstPixel.red > firstPixel.blue)
        #expect(secondPixel.blue > secondPixel.red)
    }

    @Test("A returned frame remains usable after its session is released")
    func detachedFrameLifetime() async throws {
        let data = try TestImageFactory.animatedGIF()
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )
        let source = try animatedSource(container.animation)
        var session: (any ImageAnimationSession)? = source.makeSession()
        let frame = try await session!.frame(at: 1)
        session = nil

        let pixel = try TestImageFactory.firstPixel(of: frame.image)
        #expect(pixel.blue > pixel.red)
    }

    @Test("GIF poster and frames share pixel target, scale, and admission")
    func pixelTargetAndAdmission() async throws {
        let data = try TestImageFactory.animatedGIF(width: 8, height: 4)
        let configuration = try ImageDecoderConfiguration(
            maximumOutputPixelCount: 8,
        )
        let container = try await decodedContainer(
            ImageDecoder(configuration: configuration).decode(
                data,
                pixelTarget: PixelSize(width: 4, height: 4),
                displayScale: 2,
            ),
        )
        let source = try animatedSource(container.animation)
        let frame = try await source.makeSession().frame(at: 1)

        #expect(try TestImageFactory.pixelSize(of: container.image) == CGSize(width: 4, height: 2))
        #expect(try TestImageFactory.pixelSize(of: frame.image) == CGSize(width: 4, height: 2))
        #expect(TestImageFactory.logicalSize(of: container.image) == CGSize(width: 2, height: 1))
        #expect(TestImageFactory.logicalSize(of: frame.image) == CGSize(width: 2, height: 1))
        #expect(source.estimatedDecodedByteCount(at: 0) == 32)
        #expect(source.estimatedDecodedByteCount(at: 1) == 32)
    }

    @Test("GIF frame count accepts the configured boundary and rejects above it")
    func frameCountAdmission() async throws {
        let acceptedConfiguration = try ImageDecoderConfiguration(
            maximumAnimationFrameCount: 2,
        )
        let rejectedConfiguration = try ImageDecoderConfiguration(
            maximumOutputPixelCount: 1,
            maximumAnimationFrameCount: 2,
        )
        let accepted = try TestImageFactory.animatedGIF(
            durations: [0.05, 0.1],
        )
        let rejected = try TestImageFactory.animatedGIF(
            durations: [0.05, 0.1, 0.15],
        )

        _ = try await ImageDecoder(configuration: acceptedConfiguration).decode(
            accepted,
            pixelTarget: nil,
            displayScale: 1,
        )
        await #expect(
            throws: ImageDecodingError.animationFrameLimitExceeded(
                maximumFrameCount: 2,
                requestedFrameCount: 3,
            ),
        ) {
            _ = try await ImageDecoder(configuration: rejectedConfiguration).decode(
                rejected,
                pixelTarget: nil,
                displayScale: 1,
            )
        }
    }

    @Test("RGBA frame estimate returns nil when byte arithmetic overflows")
    func frameEstimateOverflow() {
        let pixelSize = PixelSize(validWidth: UInt64.max, height: 2)

        #expect(pixelSize.estimatedRGBAByteCount == nil)
    }

    @Test("GIF logical canvas is admitted before decoding a local frame")
    func logicalCanvasAdmission() async throws {
        var bytes = Array(try TestImageFactory.animatedGIF(width: 4, height: 2))
        // GIF logical screen width/height are little-endian at bytes 6...9.
        bytes[6] = 100
        bytes[7] = 0
        bytes[8] = 100
        bytes[9] = 0
        let configuration = try ImageDecoderConfiguration(
            maximumOutputPixelCount: 9_999,
        )

        do {
            _ = try await ImageDecoder(configuration: configuration).decode(
                Data(bytes),
                pixelTarget: nil,
                displayScale: 1,
            )
            Issue.record("Expected logical canvas admission rejection")
        } catch let error as ImageDecodingError {
            #expect(
                error == .resourceLimitExceeded(
                    maximumPixelCount: 9_999,
                    requestedPixelCount: 10_000,
                ),
            )
        }
    }

    @Test("Frame index validation is explicit")
    func invalidIndex() async throws {
        let data = try TestImageFactory.animatedGIF()
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )
        let source = try animatedSource(container.animation)

        do {
            _ = try await source.makeSession().frame(at: 2)
            Issue.record("Expected frame index rejection")
        } catch let error as ImageAnimationError {
            #expect(error == .frameIndexOutOfBounds(index: 2, frameCount: 2))
        }
    }
}

private func decodedContainer(
    _ result: ImageContainer?,
) throws -> ImageContainer {
    guard let result else {
        throw ImageDecodingError.unsupportedFormat
    }
    return result
}

private func animatedSource(
    _ animation: ImageAnimation,
) throws -> AnyImageAnimationSource {
    switch animation {
    case .poster:
        throw ImageDecodingError.animatedImageSupportUnavailable
    case let .animated(source):
        return source
    }
}
