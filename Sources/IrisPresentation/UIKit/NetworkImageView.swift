//
//  NetworkImageView.swift
//  IrisPresentation
//
//  Created by weixi on 2026/8/10.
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
    private let renderedContentView: UIView

    private var input = Input.none

    /// Creates a host with Iris's static image renderer.
    public convenience init(pipeline: ImagePipeline) {
        self.init(
            pipeline: pipeline,
            renderer: StaticImageViewRenderer()
        )
    }

    /// Creates a host with a caller-selected renderer.
    ///
    /// A renderer's `contentView` can be installed in only one host at a time.
    public init(
        pipeline: ImagePipeline,
        renderer: some ImageViewRendering
    ) {
        let contentView = renderer.contentView
        precondition(
            contentView.superview == nil,
            "An ImageViewRendering instance cannot be shared by multiple hosts."
        )
        binding = NetworkImageBinding(
            pipeline: pipeline,
            renderer: renderer
        )
        renderedContentView = contentView
        super.init(frame: .zero)

        setupUI()
        observeSceneLifecycle()
        observeDisplayScale()
        updatePresentationActivity()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            resolveURLIntentIfNeeded()
        }
        updatePresentationActivity()
    }

    @available(iOS, deprecated: 17.0)
    @available(tvOS, deprecated: 17.0)
    public override func traitCollectionDidChange(
        _ previousTraitCollection: UITraitCollection?
    ) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard previousTraitCollection?.displayScale != traitCollection.displayScale else {
            return
        }
        if #unavailable(iOS 17.0, tvOS 17.0, visionOS 1.0) {
            resolveURLIntentIfNeeded()
        }
    }

    /// Resolves a URL intent using this view's current trait display scale.
    public func setImage(
        with url: URL?,
        target: CGSize? = nil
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

    private func setupUI() {
        renderedContentView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(renderedContentView)
        NSLayoutConstraint.activate([
            renderedContentView.leadingAnchor.constraint(equalTo: leadingAnchor),
            renderedContentView.trailingAnchor.constraint(equalTo: trailingAnchor),
            renderedContentView.topAnchor.constraint(equalTo: topAnchor),
            renderedContentView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private func observeSceneLifecycle() {
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(sceneDidActivate(_:)),
            name: UIScene.didActivateNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(sceneWillDeactivate(_:)),
            name: UIScene.willDeactivateNotification,
            object: nil
        )
    }

    private func observeDisplayScale() {
        if #available(iOS 17.0, tvOS 17.0, visionOS 1.0, *) {
            registerForTraitChanges([UITraitDisplayScale.self]) {
                (view: NetworkImageView, _: UITraitCollection) in
                view.resolveURLIntentIfNeeded()
            }
        }
    }

    private func resolveURLIntentIfNeeded(
        clearWhenDetached: Bool = false
    ) {
        guard case let .url(intent) = input else { return }
        guard window != nil else {
            if clearWhenDetached {
                binding.deferResolution()
            }
            return
        }

        switch PresentationRequestResolution.resolve(
            url: intent.url,
            target: intent.target,
            displayScale: traitCollection.displayScale
        ) {
        case .none:
            binding.reset()
        case .deferred:
            binding.deferResolution()
        case let .resolved(request):
            binding.setImage(request)
        case let .failed(error):
            binding.failResolution(with: error)
        }
    }

    @objc
    private func sceneDidActivate(_ notification: Notification) {
        updatePresentationActivity(
            for: notification,
            isActive: true
        )
    }

    @objc
    private func sceneWillDeactivate(_ notification: Notification) {
        updatePresentationActivity(
            for: notification,
            isActive: false
        )
    }

    private func updatePresentationActivity(
        for notification: Notification,
        isActive: Bool
    ) {
        guard let scene = notification.object as? UIScene,
              scene === window?.windowScene
        else {
            return
        }
        binding.setActive(isActive)
    }

    private func updatePresentationActivity() {
        let isActive = window?.windowScene?.activationState == .foregroundActive
        binding.setActive(isActive)
    }
}
#endif
