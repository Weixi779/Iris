//
//  PresentationLoadIdentity.swift
//  IrisPresentation
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics
import Foundation
import Iris

struct PresentationLoadIdentity: Hashable {
    private let pipeline: ObjectIdentifier
    private let url: URL
    private let pixelTarget: PixelSize?
    private let displayScale: CGFloat
    private let processorIdentifiers: [String]

    init(pipeline: ImagePipeline, request: ImageRequest) {
        self.pipeline = ObjectIdentifier(pipeline)
        url = request.url
        pixelTarget = request.pixelTarget
        displayScale = request.displayScale
        processorIdentifiers = request.processorIdentifiers
    }
}

enum PresentationRequestResolution {
    case none
    case deferred
    case resolved(ImageRequest)
    case failed(PresentationRequestError)

    static func resolve(
        url: URL?,
        target: CGSize?,
        displayScale: CGFloat,
    ) -> Self {
        guard let url else { return .none }
        guard displayScale.isFinite, displayScale > 0 else {
            return .deferred
        }

        let pixelTarget: PixelSize?
        do {
            pixelTarget = try resolvePixelTarget(
                target,
                displayScale: displayScale,
            )
        } catch {
            return .failed(error)
        }

        do {
            let request = try ImageRequest(
                url: url,
                pixelTarget: pixelTarget,
                displayScale: displayScale,
            )
            return .resolved(request)
        } catch {
            return switch error {
            case .invalidDisplayScale:
                .deferred
            }
        }
    }

    private static func resolvePixelTarget(
        _ target: CGSize?,
        displayScale: CGFloat,
    ) throws(PresentationRequestError) -> PixelSize? {
        guard let target else { return nil }
        guard target.width.isFinite,
              target.height.isFinite,
              target.width > 0,
              target.height > 0
        else {
            throw .invalidTargetSize
        }
        guard let width = pixelDimension(target.width * displayScale),
              let height = pixelDimension(target.height * displayScale)
        else {
            throw .pixelDimensionsOverflow
        }
        guard let pixelTarget = try? PixelSize(
            width: width,
            height: height,
        ) else {
            throw .invalidTargetSize
        }
        return pixelTarget
    }

    private static func pixelDimension(_ value: CGFloat) -> UInt64? {
        guard value.isFinite, value > 0 else { return nil }
        let rounded = value.rounded(.up)
        // CGFloat(UInt64.max) rounds to 2^64 on 64-bit platforms. Staying
        // strictly below that boundary keeps the conversion total.
        guard rounded < CGFloat(UInt64.max) else { return nil }
        return UInt64(rounded)
    }
}

enum PresentationRequestError: Error, Equatable, Sendable {
    case invalidTargetSize
    case pixelDimensionsOverflow
}

final class PresentationLoadToken: Sendable {}
