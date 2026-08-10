//
//  NetworkImage.swift
//  IrisPresentation
//
//  Created by weixi on 2026/8/10.
//

import CoreGraphics
import Foundation
import Iris
import SwiftUI

/// A SwiftUI image backed by a configured ``ImagePipeline``.
///
/// The URL initializer resolves its optional point target with the current
/// SwiftUI display scale. The resolved-request initializer preserves the
/// caller's geometry exactly.
@MainActor
public struct NetworkImage<Renderer: NetworkImageRendering>: View {
    @Environment(\.displayScale) private var displayScale
    @StateObject private var loader: NetworkImageLoader

    private let input: NetworkImageInput
    private let pipeline: ImagePipeline
    private let renderer: Renderer

    public init(
        _ url: URL?,
        target: CGSize? = nil,
        pipeline: ImagePipeline,
        renderer: Renderer
    ) {
        input = .url(url, target: target)
        self.pipeline = pipeline
        self.renderer = renderer
        _loader = StateObject(wrappedValue: NetworkImageLoader())
    }

    public init(
        request: ImageRequest?,
        pipeline: ImagePipeline,
        renderer: Renderer
    ) {
        input = .request(request)
        self.pipeline = pipeline
        self.renderer = renderer
        _loader = StateObject(wrappedValue: NetworkImageLoader())
    }

    public var body: some View {
        let resolution = input.resolve(displayScale: displayScale)
        let taskIdentity = resolution.swiftUITaskIdentity(pipeline: pipeline)

        Group {
            if let presentation = loader.presentation,
               taskIdentity.authorizes(presentation.loadIdentity)
            {
                renderer
                    .content(for: presentation.container)
                    .id(presentation.identity)
            }
        }
        .task(id: taskIdentity) {
            await loader.apply(resolution, pipeline: pipeline)
        }
        .onDisappear {
            loader.cancelLoading()
        }
    }
}

public extension NetworkImage where Renderer == StaticNetworkImageRenderer {
    init(
        _ url: URL?,
        target: CGSize? = nil,
        pipeline: ImagePipeline
    ) {
        self.init(
            url,
            target: target,
            pipeline: pipeline,
            renderer: StaticNetworkImageRenderer()
        )
    }

    init(
        request: ImageRequest?,
        pipeline: ImagePipeline
    ) {
        self.init(
            request: request,
            pipeline: pipeline,
            renderer: StaticNetworkImageRenderer()
        )
    }
}

enum NetworkImageInput {
    case url(URL?, target: CGSize?)
    case request(ImageRequest?)

    func resolve(displayScale: CGFloat) -> PresentationRequestResolution {
        switch self {
        case let .url(url, target):
            return PresentationRequestResolution.resolve(
                url: url,
                target: target,
                displayScale: displayScale
            )
        case let .request(request):
            guard let request else { return .none }
            return .resolved(request)
        }
    }
}

private extension PresentationRequestResolution {
    func swiftUITaskIdentity(
        pipeline: ImagePipeline
    ) -> NetworkImageTaskIdentity {
        switch self {
        case .none:
            .none
        case .deferred:
            .deferred
        case let .failed(error):
            .failed(NetworkImageResolutionFailure(error))
        case let .resolved(request):
            .resolved(
                PresentationLoadIdentity(
                    pipeline: pipeline,
                    request: request
                )
            )
        }
    }
}

enum NetworkImageTaskIdentity: Hashable {
    case none
    case deferred
    case failed(NetworkImageResolutionFailure)
    case resolved(PresentationLoadIdentity)

    func authorizes(_ loadIdentity: PresentationLoadIdentity) -> Bool {
        guard case let .resolved(identity) = self else { return false }
        return identity == loadIdentity
    }
}

enum NetworkImageResolutionFailure: Hashable {
    case invalidTargetSize
    case invalidDisplayScale
    case pixelDimensionsOverflow

    init(_ error: ImageRequestError) {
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
