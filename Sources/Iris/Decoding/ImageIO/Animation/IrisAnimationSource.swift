//
//  IrisAnimationSource.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

import Foundation
import ImageIO

struct IrisAnimationSource: ImageAnimationSource {
    let frameDurations: [Duration]
    let repetition: ImageAnimationRepetition

    private let data: Data
    private let descriptor: ImageDescriptor
    private let outputGeometry: ImageOutputGeometry
    private let configuration: ImageDecoderConfiguration
    private let estimatedFrameByteCount: Int?

    init(
        data: Data,
        source: CGImageSource,
        descriptor: ImageDescriptor,
        outputGeometry: ImageOutputGeometry,
        configuration: ImageDecoderConfiguration
    ) throws {
        frameDurations = try GIFMetadata.frameDurations(
            in: source,
            frameCount: descriptor.frameCount,
            maximumFrameCount: configuration.maximumAnimationFrameCount
        )
        try Task.checkCancellation()

        let outputPixelSize = descriptor.orientedPixelSize.aspectFit(
            within: outputGeometry.pixelTarget
        )
        self.data = data
        self.descriptor = descriptor
        self.outputGeometry = outputGeometry
        self.configuration = configuration
        estimatedFrameByteCount = outputPixelSize.estimatedRGBAByteCount
        repetition = GIFMetadata.repetition(in: data)
    }

    func estimatedDecodedByteCount(at index: Int) -> Int? {
        guard frameDurations.indices.contains(index) else { return nil }
        return estimatedFrameByteCount
    }

    func makeSession() -> any ImageAnimationSession {
        AnimationFrameReader(
            data: data,
            descriptor: descriptor,
            outputGeometry: outputGeometry,
            configuration: configuration
        )
    }
}

extension PixelSize {
    var estimatedRGBAByteCount: Int? {
        let (pixelCount, pixelCountOverflow) = width.multipliedReportingOverflow(
            by: height
        )
        guard !pixelCountOverflow else { return nil }

        let (byteCount, byteCountOverflow) = pixelCount.multipliedReportingOverflow(
            by: 4
        )
        guard !byteCountOverflow else { return nil }
        return Int(exactly: byteCount)
    }
}
