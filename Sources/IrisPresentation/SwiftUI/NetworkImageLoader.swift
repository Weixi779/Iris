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
    private(set) var state: NetworkImageLoaderState = .idle

    private(set) var requestedIdentity: PresentationLoadIdentity?
    private(set) var lastError: (any Error)?
    private(set) var resolutionError: PresentationRequestError?

    private var loadToken: PresentationLoadToken?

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
        requestedIdentity = identity
        loadToken = token
        lastError = nil
        resolutionError = nil
        presentation = nil
        state = .loading

        do {
            let container = try await pipeline.image(for: request)
            try Task.checkCancellation()
            guard loadToken === token else { return }

            presentation = NetworkImagePresentation(
                identity: ObjectIdentifier(token),
                loadIdentity: identity,
                container: container,
            )
            state = .loaded
        } catch {
            guard loadToken === token else { return }

            presentation = nil
            if Task.isCancelled || error is CancellationError {
                state = .cancelled
            } else {
                lastError = error
                state = .failed
            }
        }
    }

    /// Invalidates an in-flight execution when SwiftUI removes its task scope.
    /// A successfully loaded image is deliberately retained.
    func cancelLoading() {
        guard state == .loading else { return }
        loadToken = nil
        state = .cancelled
    }

    func reset() {
        loadToken = nil
        requestedIdentity = nil
        lastError = nil
        resolutionError = nil
        presentation = nil
        state = .idle
    }

    private func deferRequest() {
        loadToken = nil
        requestedIdentity = nil
        lastError = nil
        resolutionError = nil
        presentation = nil
        state = .deferred
    }

    private func failResolution(with error: PresentationRequestError) {
        loadToken = nil
        requestedIdentity = nil
        lastError = error
        resolutionError = error
        presentation = nil
        state = .failed
    }
}

struct NetworkImagePresentation {
    let identity: ObjectIdentifier
    let loadIdentity: PresentationLoadIdentity
    let container: ImageContainer
}

enum NetworkImageLoaderState: Equatable {
    case idle
    case deferred
    case loading
    case loaded
    case cancelled
    case failed
}
