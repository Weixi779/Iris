//
//  NetworkImageView.swift
//  IrisPresentation
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

#if canImport(UIKit) && !os(watchOS)
import Iris
import UIKit

/// A UIKit host for images produced by an immutable `ImagePipeline`.
@MainActor
public final class NetworkImageView: UIView {
    private struct URLIntent: Equatable {
        let url: URL
        let target: CGSize?
    }

    private enum Input {
        case none
        case url(URLIntent)
        case request
    }

    private let binding: NetworkImageBinding
    private let placeholderView: UIView?
    private let failureView: (@MainActor (any Error, (@MainActor () -> Void)?) -> UIView)?

    private var input = Input.none
    private var overlayView: UIView?
    private weak var renderedImageView: UIImageView?

    /// Applies content mode changes to a renderer whose content view is a UIImageView.
    public override var contentMode: UIView.ContentMode {
        didSet { renderedImageView?.contentMode = contentMode }
    }

    /// Creates a host with Iris's static image renderer.
    public convenience init(pipeline: ImagePipeline) {
        self.init(
            pipeline: pipeline,
            renderer: StaticImageViewRenderer(),
        )
    }

    /// Presents the caller's placeholder and failure views with Iris's static image renderer.
    public convenience init(
        pipeline: ImagePipeline,
        placeholderView: UIView?,
        failureView: (@MainActor (any Error, (@MainActor () -> Void)?) -> UIView)? = nil,
    ) {
        self.init(
            pipeline: pipeline,
            renderer: StaticImageViewRenderer(),
            placeholderView: placeholderView,
            failureView: failureView,
        )
    }

    /// Creates a host with a caller-selected renderer.
    ///
    /// A renderer's `contentView` can be installed in only one host at a time.
    public convenience init(
        pipeline: ImagePipeline,
        renderer: some ImageViewRendering,
    ) {
        self.init(pipeline: pipeline, renderer: renderer, placeholderView: nil)
    }

    /// Presents the caller's placeholder and failure views within the host's bounds.
    /// The failure builder receives a retry action for a failed resolved request.
    /// The placeholder and failure views belong to this host while installed.
    public init(
        pipeline: ImagePipeline,
        renderer: some ImageViewRendering,
        placeholderView: UIView?,
        failureView: (@MainActor (any Error, (@MainActor () -> Void)?) -> UIView)? = nil,
    ) {
        let contentView = renderer.contentView
        precondition(
            contentView.superview == nil,
            "An ImageViewRendering instance cannot be shared by multiple hosts.",
        )
        binding = NetworkImageBinding(
            pipeline: pipeline,
            renderer: renderer,
        )
        self.placeholderView = placeholderView
        self.failureView = failureView
        super.init(frame: .zero)

        renderedImageView = contentView as? UIImageView
        installSubview(contentView)
        binding.onStateChange = { [weak self] in self?.updatePresentation() }
        updatePresentation()
        observeDisplayScale()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            resolveURLIntentIfNeeded()
        }
    }

    /// Resolves a URL intent using this view's current trait display scale.
    public func setImage(
        with url: URL?,
        target: CGSize? = nil,
    ) {
        guard let url else {
            reset()
            return
        }

        input = .url(URLIntent(url: url, target: target))
        resolveURLIntentIfNeeded(clearWhenDetached: true)
    }

    /// Loads an already-resolved request without rewriting its pixel target or scale.
    public func setImage(_ request: ImageRequest?) {
        guard let request else {
            reset()
            return
        }

        input = .request
        binding.setImage(request)
    }

    /// Cancels an in-flight request while preserving any completed image.
    public func cancelImageRequest() {
        binding.cancelImageRequest()
    }

    /// Cancels loading and clears both the request identity and displayed image.
    public func reset() {
        input = .none
        binding.reset()
    }

    private func updatePresentation() {
        switch binding.executionState {
        case .idle, .loading, .cancelled:
            showOverlay(placeholderView)
        case .loaded:
            showOverlay(nil)
        case let .failed(failure):
            let view = failureView?(failure.error, failure.retry)
            // A caller can synchronously replace or retry the request in the builder.
            guard case let .failed(current) = binding.executionState, current === failure else { return }
            showOverlay(view)
        }
    }

    private func showOverlay(_ view: UIView?) {
        guard overlayView !== view else { return }
        let previous = overlayView
        overlayView = view
        previous?.removeFromSuperview()
        guard let view, overlayView === view else { return }
        precondition(view.superview == nil, "An overlay view can only belong to one host at a time.")
        installSubview(view)
        // UIKit can deliver a view's move callbacks before it finishes attaching the view.
        if overlayView !== view, view.superview === self {
            view.removeFromSuperview()
        }
    }

    private func installSubview(_ view: UIView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        guard view.superview === self else { return }
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private func observeDisplayScale() {
        registerForTraitChanges([UITraitDisplayScale.self]) {
            (view: NetworkImageView, _: UITraitCollection) in
            view.resolveURLIntentIfNeeded()
        }
    }

    private func resolveURLIntentIfNeeded(
        clearWhenDetached: Bool = false,
    ) {
        guard case let .url(intent) = input else { return }
        guard window != nil else {
            if clearWhenDetached {
                binding.reset()
            }
            return
        }

        switch PresentationRequestResolution.resolve(
            url: intent.url,
            target: intent.target,
            displayScale: traitCollection.displayScale,
        ) {
        case .none, .deferred:
            binding.reset()
        case let .resolved(request):
            binding.setImage(request)
        case let .failed(error):
            binding.failResolution(with: error)
        }
    }

}
#endif
