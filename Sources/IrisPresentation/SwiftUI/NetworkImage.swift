//
//  NetworkImage.swift
//  IrisPresentation
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics
import Foundation
import Iris
import SwiftUI

/// A SwiftUI image backed by a configured ``ImagePipeline``.
///
/// The URL initializer resolves its optional point target with the current
/// SwiftUI display scale. The resolved-request initializer preserves the
/// caller's pixel target and display scale exactly.
@MainActor
public struct NetworkImage<Renderer: NetworkImageRendering>: View {
    @Environment(\.displayScale) private var displayScale
    @StateObject private var loader: NetworkImageLoader

    private let input: NetworkImageInput
    private let pipeline: ImagePipeline
    private let renderer: Renderer
    private let placeholder: @MainActor () -> AnyView
    private let failure: @MainActor (any Error, (@MainActor () -> Void)?) -> AnyView

    public init(
        _ url: URL?,
        target: CGSize? = nil,
        pipeline: ImagePipeline,
        renderer: Renderer,
    ) {
        self.init(
            input: .url(url, target: target),
            pipeline: pipeline,
            renderer: renderer,
            placeholder: { EmptyView() },
            failure: { _, _ in EmptyView() },
        )
    }

    public init(
        request: ImageRequest?,
        pipeline: ImagePipeline,
        renderer: Renderer,
    ) {
        self.init(
            input: .request(request),
            pipeline: pipeline,
            renderer: renderer,
            placeholder: { EmptyView() },
            failure: { _, _ in EmptyView() },
        )
    }

    /// Presents caller-supplied content while waiting for an image or after a failure.
    /// The failure builder receives a retry action for a failed resolved request.
    public init<Placeholder: View, Failure: View>(
        _ url: URL?,
        target: CGSize? = nil,
        pipeline: ImagePipeline,
        renderer: Renderer,
        @ViewBuilder placeholder: @escaping @MainActor () -> Placeholder,
        @ViewBuilder failure: @escaping @MainActor (any Error, (@MainActor () -> Void)?) -> Failure,
    ) {
        self.init(
            input: .url(url, target: target),
            pipeline: pipeline,
            renderer: renderer,
            placeholder: placeholder,
            failure: failure,
        )
    }

    /// Presents caller-supplied content for an explicitly resolved request.
    public init<Placeholder: View, Failure: View>(
        request: ImageRequest?,
        pipeline: ImagePipeline,
        renderer: Renderer,
        @ViewBuilder placeholder: @escaping @MainActor () -> Placeholder,
        @ViewBuilder failure: @escaping @MainActor (any Error, (@MainActor () -> Void)?) -> Failure,
    ) {
        self.init(
            input: .request(request),
            pipeline: pipeline,
            renderer: renderer,
            placeholder: placeholder,
            failure: failure,
        )
    }

    private init<Placeholder: View, Failure: View>(
        input: NetworkImageInput,
        pipeline: ImagePipeline,
        renderer: Renderer,
        placeholder: @escaping @MainActor () -> Placeholder,
        failure: @escaping @MainActor (any Error, (@MainActor () -> Void)?) -> Failure,
    ) {
        self.input = input
        self.pipeline = pipeline
        self.renderer = renderer
        self.placeholder = { AnyView(placeholder()) }
        self.failure = { error, retry in AnyView(failure(error, retry)) }
        _loader = StateObject(wrappedValue: NetworkImageLoader())
    }

    public var body: some View {
        let resolution = input.resolve(displayScale: displayScale)
        let identity = resolution.swiftUITaskIdentity(pipeline: pipeline)
        let execution = NetworkImageExecutionIdentity(
            request: identity,
            retry: loader.retryIdentifier(for: identity),
        )

        Group {
            if let presentation = loader.presentation,
               identity.authorizes(presentation.loadIdentity)
            {
                renderer
                    .content(for: presentation.container)
                    .id(presentation.identity)
            } else if let result = loader.failure, result.identity == identity {
                failure(result.error, retryAction(for: result.retry))
            } else {
                placeholder()
            }
        }
        .task(id: execution) {
            await loader.apply(resolution, pipeline: pipeline)
        }
        .onDisappear {
            loader.cancelLoading()
        }
    }

    private func retryAction(for retry: NetworkImageRetry?) -> (@MainActor () -> Void)? {
        guard let retry else { return nil }
        return { [weak loader] in loader?.requestRetry(retry) }
    }
}

public extension NetworkImage where Renderer == StaticNetworkImageRenderer {
    init(
        _ url: URL?,
        target: CGSize? = nil,
        pipeline: ImagePipeline,
    ) {
        self.init(
            url,
            target: target,
            pipeline: pipeline,
            renderer: StaticNetworkImageRenderer(),
        )
    }

    init(
        request: ImageRequest?,
        pipeline: ImagePipeline,
    ) {
        self.init(
            request: request,
            pipeline: pipeline,
            renderer: StaticNetworkImageRenderer(),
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
                displayScale: displayScale,
            )
        case let .request(request):
            guard let request else { return .none }
            return .resolved(request)
        }
    }
}

private extension PresentationRequestResolution {
    func swiftUITaskIdentity(
        pipeline: ImagePipeline,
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
                    request: request,
                ),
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

private struct NetworkImageExecutionIdentity: Hashable {
    let request: NetworkImageTaskIdentity
    let retry: ObjectIdentifier?
}

enum NetworkImageResolutionFailure: Hashable {
    case invalidTargetSize
    case pixelDimensionsOverflow

    init(_ error: PresentationRequestError) {
        self = switch error {
        case .invalidTargetSize:
            .invalidTargetSize
        case .pixelDimensionsOverflow:
            .pixelDimensionsOverflow
        }
    }
}
