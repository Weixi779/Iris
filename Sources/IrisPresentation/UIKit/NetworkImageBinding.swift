//
//  NetworkImageBinding.swift
//  IrisPresentation
//
//  Created by weixi on 2026/8/10.
//

#if canImport(UIKit) && !os(watchOS)
import Foundation
import Iris

@MainActor
final class NetworkImageBinding {
    private enum ExecutionState {
        case idle
        case loading
        case loaded
        case cancelled
        case failed
    }

    private let pipeline: ImagePipeline
    private let renderer: any ImageViewRendering

    private var requestedIdentity: PresentationLoadIdentity?
    private var executionState = ExecutionState.idle
    private var loadToken: PresentationLoadToken?
    private var loadTask: Task<Void, Never>?
    private var resolutionError: PresentationRequestError?

    init(
        pipeline: ImagePipeline,
        renderer: any ImageViewRendering
    ) {
        self.pipeline = pipeline
        self.renderer = renderer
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
            request: request
        )
        if requestedIdentity == identity,
           executionState == .loading || executionState == .loaded
        {
            return
        }

        startLoad(for: request, identity: identity)
    }

    func deferResolution() {
        invalidateLoad()
        requestedIdentity = nil
        resolutionError = nil
        executionState = .idle
        renderer.reset()
    }

    func failResolution(with error: PresentationRequestError) {
        invalidateLoad()
        requestedIdentity = nil
        resolutionError = error
        executionState = .failed
        renderer.reset()
    }

    func cancelImageRequest() {
        guard executionState == .loading else { return }

        invalidateLoad()
        executionState = .cancelled
    }

    func reset() {
        invalidateLoad()
        requestedIdentity = nil
        resolutionError = nil
        executionState = .idle
        renderer.reset()
    }

    func setActive(_ isActive: Bool) {
        renderer.setActive(isActive)
    }

    private func startLoad(
        for request: ImageRequest,
        identity: PresentationLoadIdentity
    ) {
        invalidateLoad()
        requestedIdentity = identity
        resolutionError = nil
        executionState = .loading
        renderer.reset()

        let token = PresentationLoadToken()
        loadToken = token
        loadTask = Task { [weak self, pipeline] in
            do {
                let container = try await pipeline.image(for: request)
                try Task.checkCancellation()
                guard let self else { return }
                completeLoad(container, token: token)
            } catch {
                guard let self else { return }
                failLoad(token: token)
            }
        }
    }

    private func completeLoad(
        _ container: ImageContainer,
        token: PresentationLoadToken
    ) {
        guard loadToken === token, !Task.isCancelled else { return }

        loadToken = nil
        loadTask = nil
        executionState = .loaded
        renderer.display(container)
    }

    private func failLoad(token: PresentationLoadToken) {
        guard loadToken === token else { return }

        loadToken = nil
        loadTask = nil
        executionState = .failed
    }

    private func invalidateLoad() {
        loadTask?.cancel()
        loadTask = nil
        loadToken = nil
    }
}
#endif
