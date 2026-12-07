//
//  NetworkImageLoader.swift
//  IrisPresentation
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import Combine
import Foundation
import Iris

@MainActor
final class NetworkImageLoader: ObservableObject {
    @Published private(set) var presentation: NetworkImagePresentation?
    @Published private(set) var failure: NetworkImageFailure?
    private(set) var state: NetworkImageLoaderState = .idle

    private(set) var requestedIdentity: PresentationLoadIdentity?
    private var loadToken: PresentationLoadToken?
    private var retryAttempt: NetworkImageRetry?

    init() {}

    convenience init(resolution: PresentationRequestResolution, pipeline: ImagePipeline) {
        self.init()
        guard case let .resolved(request) = resolution,
              let container = pipeline.cachedImageForPresentation(for: request)
        else { return }

        let identity = PresentationLoadIdentity(pipeline: pipeline, request: request)
        let token = PresentationLoadToken()
        requestedIdentity = identity
        loadToken = token
        present(container, identity: identity, token: token)
    }

    func apply(
        _ resolution: PresentationRequestResolution,
        pipeline: ImagePipeline,
    ) async {
        guard !Task.isCancelled else { return }

        switch resolution {
        case .none:
            reset()
        case .deferred:
            deferRequest()
        case let .failed(error):
            failResolution(with: error)
        case let .resolved(request):
            await load(request, pipeline: pipeline)
        }
    }

    func load(
        _ request: ImageRequest,
        pipeline: ImagePipeline,
    ) async {
        guard !Task.isCancelled else { return }

        let identity = PresentationLoadIdentity(
            pipeline: pipeline,
            request: request,
        )
        if requestedIdentity == identity,
           state == .loading || state == .loaded
        {
            return
        }

        let token = PresentationLoadToken()
        if requestedIdentity != identity { retryAttempt = nil }
        requestedIdentity = identity
        loadToken = token
        state = .loading
        failure = nil
        presentation = nil

        do {
            let container = try await pipeline.image(for: request)
            try Task.checkCancellation()
            guard loadToken === token else { return }

            present(container, identity: identity, token: token)
        } catch {
            guard loadToken === token else { return }

            if Task.isCancelled || error is CancellationError {
                state = .cancelled
            } else {
                state = .failed
                failure = NetworkImageFailure(
                    identity: .resolved(identity),
                    error: error,
                    retry: NetworkImageRetry(loadIdentity: identity, token: token),
                )
            }
        }
    }

    private func present(
        _ container: ImageContainer,
        identity: PresentationLoadIdentity,
        token: PresentationLoadToken,
    ) {
        state = .loaded
        presentation = NetworkImagePresentation(
            identity: ObjectIdentifier(token),
            loadIdentity: identity,
            container: container,
        )
    }

    func retryIdentifier(for identity: NetworkImageTaskIdentity) -> ObjectIdentifier? {
        guard let retryAttempt, identity.authorizes(retryAttempt.loadIdentity) else { return nil }
        return ObjectIdentifier(retryAttempt.token)
    }

    func requestRetry(_ retry: NetworkImageRetry) {
        guard failure?.retry?.token === retry.token else { return }
        // The existing view task restarts for this attempt of the same request.
        retryAttempt = retry
        failure = nil
    }

    /// Invalidates the current execution or its retry action when the view disappears.
    func cancelLoading() {
        guard state == .loading || state == .failed else { return }
        loadToken = nil
        state = .cancelled
        failure = nil
    }

    func reset() {
        loadToken = nil
        requestedIdentity = nil
        retryAttempt = nil
        state = .idle
        failure = nil
        presentation = nil
    }

    private func deferRequest() {
        loadToken = nil
        requestedIdentity = nil
        retryAttempt = nil
        state = .deferred
        failure = nil
        presentation = nil
    }

    private func failResolution(with error: PresentationRequestError) {
        loadToken = nil
        requestedIdentity = nil
        retryAttempt = nil
        state = .failed
        presentation = nil
        failure = NetworkImageFailure(
            identity: .failed(NetworkImageResolutionFailure(error)),
            error: error,
            retry: nil,
        )
    }
}

struct NetworkImagePresentation {
    let identity: ObjectIdentifier
    let loadIdentity: PresentationLoadIdentity
    let container: ImageContainer
}

struct NetworkImageFailure {
    let identity: NetworkImageTaskIdentity
    let error: any Error
    let retry: NetworkImageRetry?
}

struct NetworkImageRetry {
    let loadIdentity: PresentationLoadIdentity
    let token: PresentationLoadToken
}

enum NetworkImageLoaderState: Equatable {
    case idle
    case deferred
    case loading
    case loaded
    case cancelled
    case failed
}
