//
//  GIFAnimationDecoder.swift
//  Iris
//
//  Created by weixi on 2026/12/6.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import ImageIO

struct GIFAnimationDecoder: ImageIOAnimationDecoding {
    func decode(_ input: ImageIODecodeInput) throws -> ImageContainer {
        let descriptor = try ImageDescriptor(
            frameCount: input.frameCount,
            pixelSize: GIFMetadata.canvasSize(in: input.data),
            orientation: 1,
        )
        let durations = try input.animationFrameDurations(
            dictionaryKey: kCGImagePropertyGIFDictionary,
            unclampedDelayKey: kCGImagePropertyGIFUnclampedDelayTime,
            delayKey: kCGImagePropertyGIFDelayTime,
        )
        return try input.decodedAnimation(
            descriptor: descriptor,
            frameDurations: durations,
            repetition: GIFMetadata.repetition(in: input.data),
        )
    }
}
