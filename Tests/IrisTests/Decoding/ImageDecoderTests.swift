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
        #expect(container.animation == nil, "Expected a static result")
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

        #expect(container.animation == nil, "Expected a multi-page document to use its first page")
    }

    @Test(
        "Unsupported ImageIO animation formats are not treated as posters",
        arguments: ["public.png", "public.heics", "public.avis"],
    )
    func unsupportedAnimationType(typeIdentifier: String) {
        #expect(
            ImageFormatProbe.animationKind(
                typeIdentifier: typeIdentifier,
                frameCount: 2,
            ) == .unsupported,
        )
    }

    @Test("APNG is still rejected as an unsupported animation")
    func unsupportedAPNG() async throws {
        // A two-frame PNG with an in-animation default image.
        let data = try #require(Data(base64Encoded: """
        iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAACGFjVEwAAAACAAAAA2qEwsoAAAAaZmNUTAAAAAAAAAAEAAAABAAAAAAA
        AAAAAAEACgAAV3ID4QAAABJJREFUeJxj+M/A8B8ZM5AuAAA8QB/h4IF3tAAAABpmY1RMAAAAAQAAAAIAAAACAAAAAQAAAAEAAgAKAABT
        fphwAAAAFGZkQVQAAAACeJxjYGD4/x+CoQwAP9IH+dYAwU0AAAAASUVORK5CYII=
        """, options: .ignoreUnknownCharacters))
        await #expect(throws: ImageDecodingError.animatedImageSupportUnavailable) {
            _ = try await ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1)
        }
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

@Suite("ImageIO animation decoding", .serialized)
struct ImageIOAnimationDecodingTests {
    enum Format: CaseIterable {
        case gif
        case webP
    }

    @Test("GIF and WebP decode distinct frames by index and reuse the reader", arguments: Format.allCases)
    func animatedContainer(format: Format) async throws {
        let data = switch format {
        case .gif: try TestImageFactory.animatedGIF(width: 8, height: 4)
        case .webP: try animatedWebP()
        }
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: PixelSize(width: 4, height: 4), displayScale: 2),
        )
        let animation = try #require(container.animation)

        #expect(animation.frameCount == 2)
        #expect(animation.sharesDecodedFrames)
        #expect(
            animation.frameDurations
                == [.milliseconds(50), .milliseconds(200)],
        )
        #expect(animation.estimatedDecodedByteCount(at: 0) == 32)
        #expect(animation.estimatedDecodedByteCount(at: 1) == 32)

        let frameReader = animation.makeFrameReader()
        let second = try await frameReader.frame(at: 1)
        let first = try await frameReader.frame(at: 0)
        let secondAgain = try await frameReader.frame(at: 1)

        let posterPixel = try TestImageFactory.firstPixel(of: container.image)
        let firstPixel = try TestImageFactory.firstPixel(of: first)
        let secondPixel = try TestImageFactory.firstPixel(of: second)
        let repeatedPixel = try TestImageFactory.firstPixel(of: secondAgain)
        #expect(posterPixel.red > posterPixel.blue)
        #expect(firstPixel.red > firstPixel.blue)
        #expect(secondPixel.blue > secondPixel.red)
        #expect(repeatedPixel == secondPixel)
        for image in [container.image, first, second, secondAgain] {
            #expect(try TestImageFactory.pixelSize(of: image) == CGSize(width: 4, height: 2))
            #expect(TestImageFactory.logicalSize(of: image) == CGSize(width: 2, height: 1))
        }
    }

    @Test(
        "WebP loop count describes total plays",
        arguments: [
            (UInt16(0), ImageAnimationRepetition.infinite),
            (1, .finite(additionalRepeatCount: 0)),
            (3, .finite(additionalRepeatCount: 2)),
        ],
    )
    func webPRepetition(loopCount: UInt16, expected: ImageAnimationRepetition) async throws {
        let data = try animatedWebP(loopCount: loopCount)
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )
        let animation = try #require(container.animation)
        #expect(animation.repetition == expected)
    }

    @Test("Missing or invalid WebP loop metadata plays once", arguments: [nil, -1, 1.5, 65_536] as [Double?])
    func webPInvalidRepetition(loopCount: Double?) {
        let metadataValue = loopCount.map { NSNumber(value: $0) }
        #expect(WebPAnimationDecoder.repetition(loopCount: metadataValue) == .finite(additionalRepeatCount: 0))
    }

    @Test("WebP admits the full canvas when the first frame is a smaller patch")
    func webPCanvasWithPartialFrames() async throws {
        // Two 4×4 patches on an 8×4 canvas.
        let data = try #require(Data(base64Encoded: """
        UklGRoQAAABXRUJQVlA4WAoAAAASAAAABwAAAwAAQU5JTQYAAAAAAAAAAwBBTk1GKAAAAAAAAAAAAAMAAAMAADIAAAJWUDhMDwAAAC8D
        wAAABxD9j/4HIqL/AQBBTk1GKAAAAAIAAAAAAAMAAAMAAMgAAAJWUDhMDwAAAC8DwAAABxDR//4HIqL/AQA=
        """, options: .ignoreUnknownCharacters))
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )
        let animation = try #require(container.animation)
        let reader = animation.makeFrameReader()
        let second = try await reader.frame(at: 1)
        #expect(try TestImageFactory.pixelSize(of: container.image) == CGSize(width: 8, height: 4))
        #expect(try TestImageFactory.pixelSize(of: second) == CGSize(width: 8, height: 4))
        #expect(animation.estimatedDecodedByteCount(at: 1) == 128)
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
        let source = try #require(container.animation)
        let frame = try await source.makeFrameReader().frame(at: 1)

        #expect(
            try TestImageFactory.pixelSize(of: container.image)
                == CGSize(width: 6, height: 3),
        )
        #expect(
            TestImageFactory.logicalSize(of: container.image)
                == CGSize(width: 2, height: 1),
        )
        #expect(
            try TestImageFactory.pixelSize(of: frame)
                == CGSize(width: 6, height: 3),
        )
        #expect(
            TestImageFactory.logicalSize(of: frame)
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
        let source = try #require(container.animation)

        #expect(source.repetition == expected)
    }

    @Test("The GIF decoder preserves repetition from ANIMEXTS1.0")
    func animExtsRepetition() async throws {
        var data = try TestImageFactory.animatedGIF(rawLoopCount: 2)
        let identifier = try #require(data.range(of: Data("NETSCAPE2.0".utf8)))
        data.replaceSubrange(identifier, with: "ANIMEXTS1.0".utf8)

        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )
        let animation = try #require(container.animation)
        #expect(animation.repetition == .finite(additionalRepeatCount: 2))
    }

    @Test("Each consumer receives an independent frame reader")
    func independentFrameReaders() async throws {
        let data = try TestImageFactory.animatedGIF()
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )
        let source = try #require(container.animation)
        let firstFrameReader = source.makeFrameReader()
        let secondFrameReader = source.makeFrameReader()
        #expect(firstFrameReader !== secondFrameReader)

        async let first = firstFrameReader.frame(at: 1)
        async let second = secondFrameReader.frame(at: 0)
        let (firstFrame, secondFrame) = try await (first, second)

        let firstPixel = try TestImageFactory.firstPixel(of: firstFrame)
        let secondPixel = try TestImageFactory.firstPixel(of: secondFrame)
        #expect(firstPixel.blue > firstPixel.red)
        #expect(secondPixel.red > secondPixel.blue)
    }

    @Test("A frame reader can decode a frame again after its cache entry is removed")
    func repeatedFrame() async throws {
        let data = try TestImageFactory.animatedGIF(
            durations: [0.05, 0.2],
        )
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )
        let frameReader = try #require(container.animation).makeFrameReader()

        let first = try await frameReader.frame(at: 0)
        _ = try await frameReader.frame(at: 1)
        let repeated = try await frameReader.frame(at: 0)

        let firstPixel = try TestImageFactory.firstPixel(of: first)
        let repeatedPixel = try TestImageFactory.firstPixel(of: repeated)
        #expect(firstPixel.red == repeatedPixel.red)
        #expect(firstPixel.blue == repeatedPixel.blue)
    }

    @Test("Overlapping requests on one frame reader are actor-linearized")
    func overlappingFramesOnOneFrameReader() async throws {
        let data = try TestImageFactory.animatedGIF()
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )
        let source = try #require(container.animation)
        let frameReader = source.makeFrameReader()

        async let second = frameReader.frame(at: 1)
        async let first = frameReader.frame(at: 0)
        let (firstFrame, secondFrame) = try await (first, second)

        let firstPixel = try TestImageFactory.firstPixel(of: firstFrame)
        let secondPixel = try TestImageFactory.firstPixel(of: secondFrame)
        #expect(firstPixel.red > firstPixel.blue)
        #expect(secondPixel.blue > secondPixel.red)
    }

    @Test("A returned frame remains usable after its frame reader is released")
    func detachedFrameLifetime() async throws {
        let data = try TestImageFactory.animatedGIF()
        let container = try await decodedContainer(
            ImageDecoder().decode(data, pixelTarget: nil, displayScale: 1),
        )
        let source = try #require(container.animation)
        var frameReader: (any ImageFrameReader)? = source.makeFrameReader()
        let frame = try await frameReader!.frame(at: 1)
        frameReader = nil

        let pixel = try TestImageFactory.firstPixel(of: frame)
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
        let source = try #require(container.animation)
        let frame = try await source.makeFrameReader().frame(at: 1)

        #expect(try TestImageFactory.pixelSize(of: container.image) == CGSize(width: 4, height: 2))
        #expect(try TestImageFactory.pixelSize(of: frame) == CGSize(width: 4, height: 2))
        #expect(TestImageFactory.logicalSize(of: container.image) == CGSize(width: 2, height: 1))
        #expect(TestImageFactory.logicalSize(of: frame) == CGSize(width: 2, height: 1))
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
        let source = try #require(container.animation)

        do {
            _ = try await source.makeFrameReader().frame(at: 2)
            Issue.record("Expected frame index rejection")
        } catch let error as ImageAnimationError {
            #expect(error == .frameIndexOutOfBounds(index: 2, frameCount: 2))
        }
    }
}

private func animatedWebP(loopCount: UInt16 = 3) throws -> Data {
    // An 8×4 red frame (50 ms) followed by a blue frame (200 ms), encoded losslessly.
    var data = try #require(Data(base64Encoded: """
    UklGRoQAAABXRUJQVlA4WAoAAAASAAAABwAAAwAAQU5JTQYAAAAAAAAAAwBBTk1GKAAAAAAAAAAAAAcAAAMAADIAAAJWUDhMDwAAAC8H
    wAAABxD9j/4HIqL/AQBBTk1GKAAAAAAAAAAAAAcAAAMAAMgAAAJWUDhMDwAAAC8HwAAABxDR//4HIqL/AQA=
    """, options: .ignoreUnknownCharacters))
    // The ANIM chunk stores its 16-bit little-endian loop count at bytes 42–43.
    data[42] = UInt8(truncatingIfNeeded: loopCount)
    data[43] = UInt8(loopCount >> 8)
    return data
}

private func decodedContainer(
    _ result: ImageContainer?,
) throws -> ImageContainer {
    guard let result else {
        throw ImageDecodingError.unsupportedFormat
    }
    return result
}
