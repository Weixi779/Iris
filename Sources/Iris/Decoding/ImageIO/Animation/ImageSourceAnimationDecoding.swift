//
//  ImageSourceAnimationDecoding.swift
//  Iris
//
//  Created by weixi on 2026/12/6.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import ImageIO

protocol ImageIOAnimationDecoding {
    func decode(_ input: ImageIODecodeInput) throws -> ImageContainer
}

extension ImageIODecodeInput {
    func animationFrameDurations(
        dictionaryKey: CFString,
        unclampedDelayKey: CFString,
        delayKey: CFString,
    ) throws -> [Duration] {
        try readAnimationFrameDurations(
            frameCount: frameCount,
            maximumFrameCount: configuration.maximumAnimationFrameCount,
        ) { index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let metadata = properties?[dictionaryKey] as? [CFString: Any]
            let delay = (metadata?[unclampedDelayKey] ?? metadata?[delayKey]) as? NSNumber
            guard let seconds = delay?.doubleValue,
                  seconds > 0.011,
                  let milliseconds = Int64(exactly: (seconds * 1_000).rounded())
            else {
                return .milliseconds(100)
            }
            return .milliseconds(milliseconds)
        }
    }

    func decodedAnimation(
        descriptor: ImageDescriptor,
        frameDurations: [Duration],
        repetition: ImageAnimationRepetition,
    ) throws -> ImageContainer {
        let decodedByteCount = descriptor.orientedPixelSize.aspectFit(within: geometry.pixelTarget).estimatedRGBAByteCount
        let (durationBytes, durationOverflow) = frameDurations.count.multipliedReportingOverflow(
            by: MemoryLayout<Duration>.stride,
        )
        let (retainedBytes, retainedOverflow) = data.count.addingReportingOverflow(durationBytes)

        var animation = try ImageAnimation(
            frameDurations: frameDurations,
            repetition: repetition,
            estimatedRetainedByteCount: durationOverflow || retainedOverflow ? nil : retainedBytes,
            estimatedDecodedByteCount: { _ in decodedByteCount },
        ) { [data, geometry, configuration] in
            AnimationFrameReader(
                data: data,
                descriptor: descriptor,
                geometry: geometry,
                configuration: configuration,
            )
        }
        animation.sharesDecodedFrames = true
        return try decodedContainer(descriptor: descriptor, animation: animation)
    }
}

func readAnimationFrameDurations(
    frameCount: Int,
    maximumFrameCount: Int,
    durationAtIndex: (Int) -> Duration,
) throws -> [Duration] {
    guard frameCount <= maximumFrameCount else {
        throw ImageDecodingError.animationFrameLimitExceeded(
            maximumFrameCount: maximumFrameCount,
            requestedFrameCount: frameCount,
        )
    }

    var durations: [Duration] = []
    durations.reserveCapacity(frameCount)
    for index in 0 ..< frameCount {
        try Task.checkCancellation()
        durations.append(durationAtIndex(index))
    }
    try Task.checkCancellation()
    return durations
}
