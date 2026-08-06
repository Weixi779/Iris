//
//  ImageDecodeRecipeTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/4.
//

import Foundation
@testable import Iris
import Testing

@Suite("Image decode recipe")
struct ImageDecodeRecipeTests {
    @Test("Unsupported decoders fall through in recipe order")
    func orderedFallback() async throws {
        let recorder = DecoderRecorder()
        let container = ImageContainer(
            image: try TestImageFactory.platformImage(),
            animation: .poster
        )
        let recipe = ImageDecodeRecipe(
            identity: ImageDecodeRecipeIdentity("ordered"),
            decoders: [
                TestDecoder(name: "first", outcome: .unsupported, recorder: recorder),
                TestDecoder(name: "second", outcome: .decoded(container), recorder: recorder),
            ]
        )

        _ = try await recipe.decode(Data([0x01]))

        #expect(await recorder.values == ["first", "second"])
    }

    @Test("A claimed decoder error stops fallback")
    func claimedFailureStopsChain() async throws {
        let recorder = DecoderRecorder()
        let recipe = ImageDecodeRecipe(
            identity: ImageDecodeRecipeIdentity("failure"),
            decoders: [
                TestDecoder(name: "claimed", outcome: .failure, recorder: recorder),
                TestDecoder(name: "fallback", outcome: .unsupported, recorder: recorder),
            ]
        )

        await #expect(throws: TestDecoderError.claimedFailure) {
            _ = try await recipe.decode(Data([0x01]))
        }
        #expect(await recorder.values == ["claimed"])
    }

    @Test("All unsupported decoders produce an explicit error")
    func unsupportedFormat() async {
        let recipe = ImageDecodeRecipe(
            identity: ImageDecodeRecipeIdentity("unsupported"),
            decoders: [
                TestDecoder(
                    name: "only",
                    outcome: .unsupported,
                    recorder: DecoderRecorder()
                ),
            ]
        )

        await #expect(throws: ImageDecodingError.unsupportedFormat) {
            _ = try await recipe.decode(Data([0x01]))
        }
    }

    @Test("A custom QOI decoder can precede the built-in decoder")
    func customQOIDecoder() async throws {
        let recipe = ImageDecodeRecipe(
            identity: ImageDecodeRecipeIdentity("qoi"),
            decoders: [
                FakeQOIDecoder(image: try TestImageFactory.platformImage()),
                ImageDecoder(),
            ]
        )

        let container = try await recipe.decode(Data([0x71, 0x6F, 0x69, 0x66]))
        if case .poster = container.animation {
            // Expected.
        } else {
            Issue.record("Expected a static custom result")
        }
    }

    @Test("A decoder carries its format-specific configuration")
    func configuredDecoder() async throws {
        let container = ImageContainer(
            image: try TestImageFactory.platformImage(),
            animation: .poster
        )
        let recipe = ImageDecodeRecipe(
            identity: ImageDecodeRecipeIdentity("configured-decoder"),
            decoders: [ConfiguredDecoder(flavor: "iris", container: container)]
        )

        let result = try await recipe.decode(Data("iris".utf8))

        if case .poster = result.animation {
            // Expected.
        } else {
            Issue.record("Expected a static configured result")
        }
    }
}

@Suite("Decode recipe identity")
struct ImageDecodeRecipeIdentityTests {
    @Test("Identity equality includes concrete type and value")
    func typeAndValue() {
        let first = ImageDecodeRecipeIdentity(RecipeIdentityValue(value: 1))
        let equal = ImageDecodeRecipeIdentity(RecipeIdentityValue(value: 1))
        let differentValue = ImageDecodeRecipeIdentity(RecipeIdentityValue(value: 2))
        let differentType = ImageDecodeRecipeIdentity(OtherRecipeIdentityValue(value: 1))

        #expect(first == equal)
        #expect(first != differentValue)
        #expect(first != differentType)
    }

    @Test("Unique identities are stable when copied and distinct across calls")
    func uniqueIdentitySemantics() {
        let first = ImageDecodeRecipeIdentity.unique()
        let copy = first
        let second = ImageDecodeRecipeIdentity.unique()

        #expect(first == copy)
        #expect(first != second)
    }

    @Test("Work identity requires both an encoded snapshot and recipe identity")
    func workIdentity() {
        let encoded = EncodedDataWorkIdentity()
        let recipe = ImageDecodeRecipeIdentity(RecipeIdentityValue(value: 1))

        #expect(
            DecodeWorkIdentity(encodedData: encoded, recipe: recipe)
                == DecodeWorkIdentity(encodedData: encoded, recipe: recipe)
        )
        #expect(
            DecodeWorkIdentity(encodedData: encoded, recipe: recipe)
                != DecodeWorkIdentity(
                    encodedData: EncodedDataWorkIdentity(),
                    recipe: recipe
                )
        )
        #expect(
            DecodeWorkIdentity(encodedData: encoded, recipe: recipe)
                != DecodeWorkIdentity(
                    encodedData: encoded,
                    recipe: ImageDecodeRecipeIdentity(RecipeIdentityValue(value: 2))
                )
        )
    }
}

private enum TestDecoderOutcome: Sendable {
    case unsupported
    case decoded(ImageContainer)
    case failure
}

private enum TestDecoderError: Error {
    case claimedFailure
}

private actor DecoderRecorder {
    private(set) var values: [String] = []

    func record(_ value: String) {
        values.append(value)
    }
}

private struct TestDecoder: ImageDecoding {
    let name: String
    let outcome: TestDecoderOutcome
    let recorder: DecoderRecorder

    func decode(
        _ data: Data,
        size: ImageDecodingSize?
    ) async throws -> ImageContainer? {
        await recorder.record(name)
        switch outcome {
        case .unsupported:
            return nil
        case let .decoded(container):
            return container
        case .failure:
            throw TestDecoderError.claimedFailure
        }
    }
}

private struct FakeQOIDecoder: ImageDecoding {
    let image: PlatformImage

    func decode(
        _ data: Data,
        size: ImageDecodingSize?
    ) async throws -> ImageContainer? {
        guard data.starts(with: [0x71, 0x6F, 0x69, 0x66]) else {
            return nil
        }
        return ImageContainer(image: image, animation: .poster)
    }
}

private struct ConfiguredDecoder: ImageDecoding {
    let flavor: String
    let container: ImageContainer

    func decode(
        _ data: Data,
        size: ImageDecodingSize?
    ) async throws -> ImageContainer? {
        guard data == Data(flavor.utf8) else {
            return nil
        }
        return container
    }
}

private struct RecipeIdentityValue: Hashable, Sendable {
    let value: Int
}

private struct OtherRecipeIdentityValue: Hashable, Sendable {
    let value: Int
}
