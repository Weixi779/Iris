//
//  PresentationLoadIdentity.swift
//  IrisPresentation
//
//  Created by weixi on 2026/8/10.
//

import CoreGraphics
import Foundation
import Iris

struct PresentationLoadIdentity: Hashable {
    private let pipeline: ObjectIdentifier
    private let url: URL
    private let outputGeometry: ImageOutputGeometry

    init(pipeline: ImagePipeline, request: ImageRequest) {
        self.pipeline = ObjectIdentifier(pipeline)
        url = request.url
        outputGeometry = request.outputGeometry
    }
}

enum PresentationRequestResolution {
    case none
    case deferred
    case resolved(ImageRequest)
    case failed(ImageRequestError)

    static func resolve(
        url: URL?,
        target: CGSize?,
        displayScale: CGFloat
    ) -> Self {
        guard let url else { return .none }
        guard displayScale.isFinite, displayScale > 0 else {
            return .deferred
        }

        do {
            return .resolved(
                try ImageRequest(
                    url: url,
                    target: target,
                    displayScale: displayScale
                )
            )
        } catch {
            return .failed(error)
        }
    }
}

final class PresentationLoadToken: Sendable {}
