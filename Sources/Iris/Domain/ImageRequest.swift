//
//  ImageRequest.swift
//  Iris
//
//  Created by weixi on 2026/8/6.
//

import CoreGraphics
import Foundation

/// A stable description of the image result requested by a caller.
///
/// `target` is an optional point-size intent rather than an exact output size.
/// Each edge is rounded up after multiplication by `displayScale`; that
/// resolved pixel size is the actual maximum output boundary. The resulting
/// logical size may therefore exceed `target` by less than
/// `1 / displayScale` on each edge.
///
/// `displayScale` is always explicit because it remains part of the resulting
/// platform image even when no target downsampling is requested. Use
/// ``init(url:)`` for deterministic original-pixel output represented at `@1x`.
public struct ImageRequest: Sendable {
    public let url: URL
    public let target: CGSize?
    public let displayScale: CGFloat

    package let outputGeometry: ImageOutputGeometry

    /// Creates an original-pixel request represented at `@1x`.
    ///
    /// This initializer does not infer a screen or presentation environment.
    public init(url: URL) {
        self.url = url
        target = nil
        displayScale = 1
        outputGeometry = .originalAt1x
    }

    public init(
        url: URL,
        target: CGSize? = nil,
        displayScale: CGFloat
    ) throws(ImageRequestError) {
        do {
            let outputGeometry = try ImageOutputGeometry(
                target: target,
                displayScale: displayScale
            )
            self.url = url
            self.target = target
            self.displayScale = displayScale
            self.outputGeometry = outputGeometry
        } catch {
            throw ImageRequestError(error)
        }
    }
}

public enum ImageRequestError: Error, Equatable, Sendable {
    case invalidTargetSize
    case invalidDisplayScale
    case pixelDimensionsOverflow

    init(_ error: ImageOutputGeometryError) {
        self = switch error {
        case .invalidTargetSize:
            .invalidTargetSize
        case .invalidDisplayScale:
            .invalidDisplayScale
        case .pixelDimensionsOverflow:
            .pixelDimensionsOverflow
        }
    }
}
