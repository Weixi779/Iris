//
//  ImageIOAnimationFormat.swift
//  Iris
//
//  Created by weixi on 2026/12/6.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import ImageIO

enum ImageIOAnimationFormat: Equatable {
    case gif
    case webP

    func makeAnimation(
        data: Data,
        source: CGImageSource,
        descriptor: ImageDescriptor,
        pixelTarget: PixelSize?,
        displayScale: CGFloat,
        configuration: ImageDecoderConfiguration,
    ) throws -> ImageAnimation {
        let durations = try Self.frameDurations(
            frameCount: descriptor.frameCount,
            maximumFrameCount: configuration.maximumAnimationFrameCount,
        ) { index in
            frameDuration(at: index, in: source)
        }
        let decodedByteCount = descriptor.orientedPixelSize.aspectFit(within: pixelTarget).estimatedRGBAByteCount
        let (durationBytes, durationOverflow) = durations.count.multipliedReportingOverflow(
            by: MemoryLayout<Duration>.stride,
        )
        let (retainedBytes, retainedOverflow) = data.count.addingReportingOverflow(durationBytes)

        return try ImageAnimation(
            frameDurations: durations,
            repetition: repetition(in: source, data: data),
            estimatedRetainedByteCount: durationOverflow || retainedOverflow ? nil : retainedBytes,
            estimatedDecodedByteCount: { _ in decodedByteCount },
        ) {
            AnimationFrameReader(
                data: data,
                descriptor: descriptor,
                pixelTarget: pixelTarget,
                displayScale: displayScale,
                configuration: configuration,
            )
        }
    }

    static func frameDurations(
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

    private func frameDuration(at index: Int, in source: CGImageSource) -> Duration {
        let keys = delayKeys
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let metadata = properties?[keys.dictionary] as? [CFString: Any]
        let delay = (metadata?[keys.unclamped] ?? metadata?[keys.clamped]) as? NSNumber
        guard let seconds = delay?.doubleValue,
              seconds > 0.011,
              let milliseconds = Int64(exactly: (seconds * 1_000).rounded())
        else {
            return .milliseconds(100)
        }
        return .milliseconds(milliseconds)
    }

    private var delayKeys: (dictionary: CFString, unclamped: CFString, clamped: CFString) {
        switch self {
        case .gif:
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime)
        case .webP:
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime)
        }
    }

    private func repetition(in source: CGImageSource, data: Data) -> ImageAnimationRepetition {
        switch self {
        case .gif:
            return GIFMetadata.repetition(in: data)
        case .webP:
            let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
            let metadata = properties?[kCGImagePropertyWebPDictionary] as? [CFString: Any]
            guard let totalPlays = metadata?[kCGImagePropertyWebPLoopCount] as? UInt16 else {
                return .finite(additionalRepeatCount: 0)
            }
            return totalPlays == 0 ? .infinite : .finite(additionalRepeatCount: UInt(totalPlays - 1))
        }
    }
}
