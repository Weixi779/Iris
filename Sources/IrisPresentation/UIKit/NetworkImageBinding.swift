//
//  NetworkImageBinding.swift
//  IrisPresentation
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

#if canImport(UIKit) && !os(watchOS)
import Foundation
import Iris

@MainActor
final class NetworkImageBinding {
    final class Failure {
        let error: any Error
        let retry: (@MainActor () -> Void)?

        init(error: any Error, retry: (@MainActor () -> Void)? = nil) {
            self.error = error
            self.retry = retry
        }
    }

    enum ExecutionState {
        case idle
        case loading
        case loaded
        case cancelled
        case failed(Failure)

        var keepsCurrentRequest: Bool {
            switch self {
            case .loading, .loaded: true
            case .idle, .cancelled, .failed: false
            }
        }
    }

    private let pipeline: ImagePipeline
    private let renderer: any ImageViewRendering

    var onStateChange: (() -> Void)?
    private(set) var executionState = ExecutionState.idle
    private var requestedIdentity: PresentationLoadIdentity?
    private var loadToken: PresentationLoadToken?
    private var loadTask: Task<Void, Never>?

    init(
        pipeline: ImagePipeline,
        renderer: any ImageViewRendering,
    ) {
        self.pipeline = pipeline
        self.renderer = bindRenderer(renderer, to: pipeline)
    }

    isolated deinit {
        loadTask?.cancel()
        renderer.reset()
    }

    func setImage(_ request: ImageRequest?) {
        guard let request else {
            reset()
            return
        }

        let identity = PresentationLoadIdentity(
            pipeline: pipeline,
            request: request,
        )
        if requestedIdentity == identity, executionState.keepsCurrentRequest {
            return
        }

        startLoad(for: request, identity: identity)
    }

    func failResolution(with error: PresentationRequestError) {
        clearPresentation(to: .failed(Failure(error: error)))
    }

    func cancelImageRequest() {
        guard case .loading = executionState else { return }

        invalidateLoad()
        executionState = .cancelled
    }

    func reset() {
        clearPresentation(to: .idle)
    }

    private func clearPresentation(to state: ExecutionState) {
        invalidateLoad()
        requestedIdentity = nil
        executionState = state
        renderer.reset()
        onStateChange?()
    }

    private func startLoad(
        for request: ImageRequest,
        identity: PresentationLoadIdentity,
    ) {
        invalidateLoad()
        let token = PresentationLoadToken()
        requestedIdentity = identity
        loadToken = token
        executionState = .loading
        renderer.reset()
        guard loadToken === token else { return }

        if let container = pipeline.cachedImageForPresentation(for: request) {
            completeLoad(container, token: token)
            return
        }

        loadTask = Task { [weak self, pipeline] in
            do {
                let container = try await pipeline.image(for: request)
                try Task.checkCancellation()
                guard let self else { return }
                completeLoad(container, token: token)
            } catch {
                guard let self else { return }
                failLoad(error, request: request, identity: identity, token: token)
            }
        }
        onStateChange?()
    }

    private func completeLoad(
        _ container: ImageContainer,
        token: PresentationLoadToken,
    ) {
        guard loadToken === token, !Task.isCancelled else { return }

        loadToken = nil
        loadTask = nil
        executionState = .loaded
        renderer.display(container)
        onStateChange?()
    }

    private func failLoad(
        _ error: any Error,
        request: ImageRequest,
        identity: PresentationLoadIdentity,
        token: PresentationLoadToken,
    ) {
        guard loadToken === token else { return }

        loadTask = nil
        guard !Task.isCancelled, !(error is CancellationError) else {
            loadToken = nil
            executionState = .cancelled
            return
        }

        let failure = Failure(error: error) { [weak self] in
            guard let self,
                  loadToken === token,
                  requestedIdentity == identity,
                  case .failed = executionState
            else { return }

            startLoad(for: request, identity: identity)
        }
        executionState = .failed(failure)
        onStateChange?()
    }

    private func invalidateLoad() {
        loadTask?.cancel()
        loadTask = nil
        loadToken = nil
    }
}
#endif
