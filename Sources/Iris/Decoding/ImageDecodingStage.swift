//
//  ImageDecodingStage.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

import Foundation

struct ImageDecodingStage: Sendable {
    private let workPool = WorkPool<DecodeWorkIdentity, ImageContainer>()

    func decode(
        _ encodedData: EncodedImageData,
        recipe: ImageDecodeRecipe,
        priority: TaskPriority? = nil
    ) async throws -> ImageContainer {
        let subscription = await subscribe(
            encodedData,
            recipe: recipe,
            priority: priority
        )
        return try await subscription.value()
    }

    func subscribe(
        _ encodedData: EncodedImageData,
        recipe: ImageDecodeRecipe,
        priority: TaskPriority? = nil
    ) async -> WorkSubscription<ImageContainer> {
        let identity = DecodeWorkIdentity(
            encodedData: encodedData.workIdentity,
            recipe: recipe.identity
        )
        return await workPool.subscribe(to: identity, priority: priority) {
            try await recipe.decode(encodedData.data)
        }
    }
}
