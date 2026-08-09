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
/// `target` is an optional maximum logical-size boundary in points.
/// `displayScale` is always explicit because it remains part of the resulting
/// platform image even when no target downsampling is requested.
public struct ImageRequest: Sendable {
    public let url: URL
    public let target: CGSize?
    public let displayScale: CGFloat

    let outputGeometry: ImageOutputGeometry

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
