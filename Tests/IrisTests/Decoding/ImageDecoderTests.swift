//
//  ImageDecoderTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/2.
//

import CoreGraphics
import Foundation
@testable import Iris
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
            size: nil
        )

        #expect(result == nil)
    }

    @Test("A damaged runtime-supported PNG is a claimed failure")
    func damagedPNG() async throws {
        let data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        do {
            _ = try await ImageDecoder().decode(
                data,
                size: nil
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
            ImageDecoder().decode(data, size: nil)
        )

        #expect(try TestImageFactory.pixelSize(of: container.image) == CGSize(width: 8, height: 4))
        if case .poster = container.animation {
            // Expected.
        } else {
            Issue.record("Expected a static result")
        }
    }

    @Test("Multiple TIFF pages are not mistaken for animation frames")
    func multiPageTIFF() async throws {
        let data = try TestImageFactory.multiPageTIFF()
        let container = try await decodedContainer(
            ImageDecoder().decode(data, size: nil)
        )

        if case .poster = container.animation {
            // Expected.
        } else {
            Issue.record("Expected a multi-page document to use its first page")
        }
    }

    @Test(
        "Unsupported ImageIO animation formats are not treated as posters",
        arguments: ["public.png", "org.webmproject.webp", "public.heics", "public.avis"]
    )
    func unsupportedAnimationType(typeIdentifier: String) {
        #expect(
            ImageFormatProbe.animationKind(
                typeIdentifier: typeIdentifier,
                frameCount: 2
            ) == .unsupported
        )
    }

    @Test("Size downsampling preserves aspect ratio and platform scale")
    func sizeDownsample() async throws {
        let data = try TestImageFactory.encodedImage(width: 8, height: 4)
        let size = try ImageDecodingSize(
            size: CGSize(width: 1, height: 1),
            scale: 2
        )
        let container = try await decodedContainer(
            ImageDecoder().decode(
                data,
                size: size
            )
        )

        #expect(try TestImageFactory.pixelSize(of: container.image) == CGSize(width: 2, height: 1))
        #expect(TestImageFactory.logicalSize(of: container.image) == CGSize(width: 1, height: 0.5))
    }

    @Test("A decoding size does not upscale")
    func noUpscale() async throws {
        let data = try TestImageFactory.encodedImage(width: 4, height: 2)
        let size = try ImageDecodingSize(
            size: CGSize(width: 100, height: 100),
            scale: 2
        )
        let container = try await decodedContainer(
            ImageDecoder().decode(
                data,
                size: size
            )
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
            orientation: 6
        )
        let container = try await decodedContainer(
            ImageDecoder().decode(data, size: nil)
        )

        #expect(try TestImageFactory.pixelSize(of: container.image) == CGSize(width: 2, height: 4))
    }

    @Test("Orientation is resolved before a non-square decoding size")
    func orientedSize() async throws {
        let data = try TestImageFactory.encodedImage(
            width: 6,
            height: 2,
            type: .jpeg,
            orientation: 6
        )
        let size = try ImageDecodingSize(
            size: CGSize(width: 2, height: 3),
            scale: 1
        )
        let container = try await decodedContainer(
            ImageDecoder().decode(data, size: size)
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
            size: nil
        )
        do {
            _ = try await ImageDecoder(configuration: rejected).decode(
                data,
                size: nil
            )
            Issue.record("Expected pixel admission rejection")
        } catch let error as ImageDecodingError {
            #expect(
                error == .resourceLimitExceeded(
                    maximumPixelCount: 7,
                    requestedPixelCount: 8
                )
            )
        }
    }

    @Test("A large source with a safe size is admitted by output size")
    func sizeAdmission() async throws {
        let data = try TestImageFactory.encodedImage(width: 16, height: 8)
        let configuration = try ImageDecoderConfiguration(
            maximumOutputPixelCount: 8
        )
        let size = try ImageDecodingSize(
            size: CGSize(width: 4, height: 2),
            scale: 1
        )

        let container = try await decodedContainer(
            ImageDecoder(configuration: configuration).decode(
                data,
                size: size
            )
        )
        #expect(try TestImageFactory.pixelSize(of: container.image) == CGSize(width: 4, height: 2))
    }

    @Test("A zero pixel policy is rejected")
    func invalidConfiguration() {
        do {
            _ = try ImageDecoderConfiguration(maximumOutputPixelCount: 0)
            Issue.record("Expected invalid configuration")
        } catch let error as ImageDecoderConfigurationError {
            #expect(error == .invalidMaximumOutputPixelCount)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Output validation allows a safe undersized image")
    func undersizedOutput() throws {
        let size = try ImageDecodingSize(
            size: CGSize(width: 10, height: 5),
            scale: 1
        )
        try validateDecodedImageSize(
            PixelSize(validWidth: 4, height: 2),
            maximumDimension: 10,
            size: size,
            configuration: .default
        )
    }

    @Test(
        "Output validation rejects either axis beyond ImageIO's scalar maximum",
        arguments: [
            PixelSize(validWidth: 11, height: 5),
            PixelSize(validWidth: 5, height: 11),
        ]
    )
    func scalarMaximum(actual: PixelSize) throws {
        #expect(throws: ImageDecodingError.unexpectedOutputDimensions) {
            try validateDecodedImageSize(
                actual,
                maximumDimension: 10,
                size: nil,
                configuration: .default
            )
        }
    }

    @Test("Output validation preserves the Size narrow-axis bound")
    func sizeNarrowAxis() throws {
        let size = try ImageDecodingSize(
            size: CGSize(width: 10, height: 4),
            scale: 1
        )
        #expect(throws: ImageDecodingError.unexpectedOutputDimensions) {
            try validateDecodedImageSize(
                PixelSize(validWidth: 5, height: 5),
                maximumDimension: 10,
                size: size,
                configuration: .default
            )
        }
    }
}

@Suite("Iris animation", .serialized)
struct IrisAnimationTests {
    @Test("GIF produces an animated source with decoded frames")
    func animatedContainer() async throws {
        let data = try TestImageFactory.animatedGIF(
            durations: [0.05, 0.2],
            rawLoopCount: 0
        )
        let container = try await decodedContainer(
            ImageDecoder().decode(data, size: nil)
        )
        let source = try animatedSource(container.animation)

        #expect(source.frameCount == 2)

        let session = source.makeSession()
        let first = try await session.frame(at: 0)
        let second = try await session.frame(at: 1)
        #expect(first.duration == .milliseconds(50))
        #expect(second.duration == .milliseconds(200))

        let firstPixel = try TestImageFactory.firstPixel(of: first.image)
        let secondPixel = try TestImageFactory.firstPixel(of: second.image)
        #expect(firstPixel.red > firstPixel.blue)
        #expect(secondPixel.blue > secondPixel.red)
    }

    @Test(
        "GIF loop extension preserves additional-repeat semantics",
        arguments: [
            (Optional<UInt16>.none, ImageAnimationRepetition.finite(additionalRepeatCount: 0)),
            (.some(0), .infinite),
            (.some(1), .finite(additionalRepeatCount: 1)),
            (.some(2), .finite(additionalRepeatCount: 2)),
        ]
    )
    func repetition(
        rawLoopCount: UInt16?,
        expected: ImageAnimationRepetition
    ) async throws {
        let data = try TestImageFactory.animatedGIF(rawLoopCount: rawLoopCount)
        let container = try await decodedContainer(
            ImageDecoder().decode(data, size: nil)
        )
        let source = try animatedSource(container.animation)

        #expect(source.repetition == expected)
    }

    @Test("Each consumer receives an independent session")
    func independentSessions() async throws {
        let data = try TestImageFactory.animatedGIF()
        let container = try await decodedContainer(
            ImageDecoder().decode(data, size: nil)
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
            durations: [0.05, 0.2]
        )
        let container = try await decodedContainer(
            ImageDecoder().decode(data, size: nil)
        )
        let session = try animatedSource(container.animation).makeSession()

        let first = try await session.frame(at: 0)
        _ = try await session.frame(at: 1)
        let repeated = try await session.frame(at: 0)

        #expect(first.duration == repeated.duration)
        let firstPixel = try TestImageFactory.firstPixel(of: first.image)
        let repeatedPixel = try TestImageFactory.firstPixel(of: repeated.image)
        #expect(firstPixel.red == repeatedPixel.red)
        #expect(firstPixel.blue == repeatedPixel.blue)
    }

    @Test("Overlapping requests on one session are actor-linearized")
    func overlappingFramesOnOneSession() async throws {
        let data = try TestImageFactory.animatedGIF()
        let container = try await decodedContainer(
            ImageDecoder().decode(data, size: nil)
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
            ImageDecoder().decode(data, size: nil)
        )
        let source = try animatedSource(container.animation)
        var session: (any ImageAnimationSession)? = source.makeSession()
        let frame = try await session!.frame(at: 1)
        session = nil

        let pixel = try TestImageFactory.firstPixel(of: frame.image)
        #expect(pixel.blue > pixel.red)
    }

    @Test("GIF poster and frames share Size and pixel admission")
    func sizeAndAdmission() async throws {
        let data = try TestImageFactory.animatedGIF(width: 8, height: 4)
        let size = try ImageDecodingSize(
            size: CGSize(width: 2, height: 2),
            scale: 1
        )
        let configuration = try ImageDecoderConfiguration(
            maximumOutputPixelCount: 2
        )
        let container = try await decodedContainer(
            ImageDecoder(configuration: configuration).decode(
                data,
                size: size
            )
        )
        let source = try animatedSource(container.animation)
        let frame = try await source.makeSession().frame(at: 1)

        #expect(try TestImageFactory.pixelSize(of: container.image) == CGSize(width: 2, height: 1))
        #expect(try TestImageFactory.pixelSize(of: frame.image) == CGSize(width: 2, height: 1))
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
            maximumOutputPixelCount: 9_999
        )

        do {
            _ = try await ImageDecoder(configuration: configuration).decode(
                Data(bytes),
                size: nil
            )
            Issue.record("Expected logical canvas admission rejection")
        } catch let error as ImageDecodingError {
            #expect(
                error == .resourceLimitExceeded(
                    maximumPixelCount: 9_999,
                    requestedPixelCount: 10_000
                )
            )
        }
    }

    @Test("Frame index validation is explicit")
    func invalidIndex() async throws {
        let data = try TestImageFactory.animatedGIF()
        let container = try await decodedContainer(
            ImageDecoder().decode(data, size: nil)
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
    _ result: ImageContainer?
) throws -> ImageContainer {
    guard let result else {
        throw ImageDecodingError.unsupportedFormat
    }
    return result
}

private func animatedSource(
    _ animation: ImageAnimation
) throws -> AnyImageAnimationSource {
    switch animation {
    case .poster:
        throw ImageDecodingError.animatedImageSupportUnavailable
    case let .animated(source):
        return source
    }
}
