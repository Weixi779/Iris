//
//  IrisAnimationSource.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import ImageIO

struct IrisAnimationSource: ImageAnimationSource {
    let frameDurations: [Duration]
    let repetition: ImageAnimationRepetition

    private let data: Data
    private let descriptor: ImageDescriptor
    private let pixelTarget: PixelSize?
    private let displayScale: CGFloat
    private let configuration: ImageDecoderConfiguration
    private let estimatedFrameByteCount: Int?

    init(
        data: Data,
        source: CGImageSource,
        descriptor: ImageDescriptor,
        pixelTarget: PixelSize?,
        displayScale: CGFloat,
        configuration: ImageDecoderConfiguration,
    ) throws {
        frameDurations = try GIFMetadata.frameDurations(
            in: source,
            frameCount: descriptor.frameCount,
            maximumFrameCount: configuration.maximumAnimationFrameCount,
        )
        try Task.checkCancellation()

        let outputPixelSize = descriptor.orientedPixelSize.aspectFit(
            within: pixelTarget,
        )
        self.data = data
        self.descriptor = descriptor
        self.pixelTarget = pixelTarget
        self.displayScale = displayScale
        self.configuration = configuration
        estimatedFrameByteCount = outputPixelSize.estimatedRGBAByteCount
        repetition = GIFMetadata.repetition(in: data)
    }

    var estimatedRetainedByteCount: Int? {
        let (durationBytes, durationOverflow) = frameDurations.count.multipliedReportingOverflow(
            by: MemoryLayout<Duration>.stride,
        )
        let (total, totalOverflow) = data.count.addingReportingOverflow(durationBytes)
        return durationOverflow || totalOverflow ? nil : total
    }

    func estimatedDecodedByteCount(at index: Int) -> Int? {
        guard frameDurations.indices.contains(index) else { return nil }
        return estimatedFrameByteCount
    }

    func makeSession() -> any ImageAnimationSession {
        AnimationFrameReader(
            data: data,
            descriptor: descriptor,
            pixelTarget: pixelTarget,
            displayScale: displayScale,
            configuration: configuration,
        )
    }
}

extension PixelSize {
    var estimatedRGBAByteCount: Int? {
        let (pixelCount, pixelCountOverflow) = width.multipliedReportingOverflow(
            by: height,
        )
        guard !pixelCountOverflow else { return nil }

        let (byteCount, byteCountOverflow) = pixelCount.multipliedReportingOverflow(
            by: 4,
        )
        guard !byteCountOverflow else { return nil }
        return Int(exactly: byteCount)
    }
}
