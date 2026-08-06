//
//  IrisAnimationSource.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

import Foundation

struct IrisAnimationSource: ImageAnimationSource {
    let frameCount: Int
    let repetition: ImageAnimationRepetition

    private let data: Data
    private let descriptor: ImageDescriptor
    private let size: ImageDecodingSize?
    private let configuration: ImageDecoderConfiguration

    init(
        data: Data,
        descriptor: ImageDescriptor,
        size: ImageDecodingSize?,
        configuration: ImageDecoderConfiguration
    ) throws {
        guard descriptor.frameCount >= 2 else {
            throw ImageAnimationError.invalidFrameCount(descriptor.frameCount)
        }
        self.data = data
        self.descriptor = descriptor
        self.size = size
        self.configuration = configuration
        frameCount = descriptor.frameCount
        repetition = GIFMetadata.repetition(in: data)
    }

    func makeSession() -> any ImageAnimationSession {
        AnimationFrameReader(
            data: data,
            descriptor: descriptor,
            size: size,
            configuration: configuration
        )
    }
}
