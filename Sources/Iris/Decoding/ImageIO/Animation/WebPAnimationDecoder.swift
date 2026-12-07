//
//  WebPAnimationDecoder.swift
//  Iris
//
//  Created by weixi on 2026/12/6.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import ImageIO

struct WebPAnimationDecoder: ImageIOAnimationDecoding {
    func decode(_ input: ImageIODecodeInput) throws -> ImageContainer {
        let descriptor = try ImageDescriptor(source: input.source, frameCount: input.frameCount)
        let durations = try input.animationFrameDurations(
            dictionaryKey: kCGImagePropertyWebPDictionary,
            unclampedDelayKey: kCGImagePropertyWebPUnclampedDelayTime,
            delayKey: kCGImagePropertyWebPDelayTime,
        )
        return try input.decodedAnimation(
            descriptor: descriptor,
            frameDurations: durations,
            repetition: Self.repetition(in: input.source),
        )
    }

    private static func repetition(in source: CGImageSource) -> ImageAnimationRepetition {
        let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let metadata = properties?[kCGImagePropertyWebPDictionary] as? [CFString: Any]
        return repetition(loopCount: metadata?[kCGImagePropertyWebPLoopCount] as? NSNumber)
    }

    static func repetition(loopCount: NSNumber?) -> ImageAnimationRepetition {
        guard let loopCount, let totalPlays = UInt16(exactly: loopCount.doubleValue) else {
            return .finite(additionalRepeatCount: 0)
        }
        return totalPlays == 0 ? .infinite : .finite(additionalRepeatCount: UInt(totalPlays - 1))
    }
}
