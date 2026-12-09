//
//  AnimatedImageViewRenderer.swift
//  IrisAnimation
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

#if canImport(UIKit) && !os(watchOS)
import Iris
import IrisPresentation
import UIKit

/// Presents poster images and optionally plays animated image containers.
@MainActor
public final class AnimatedImageViewRenderer: NSObject, ImageViewRendering {
    private final class PlayerToken {}

    @MainActor
    struct ActivityContext {
        let isActive: (UIView) -> Bool
        let notificationBelongsToScene: (Notification, UIView) -> Bool

        static let platform = ActivityContext(
            isActive: { view in
                view.window?.windowScene?.activationState == .foregroundActive
            },
            notificationBelongsToScene: { notification, view in
                guard let scene = notification.object as? UIScene else {
                    return false
                }
                return scene === view.window?.windowScene
            },
        )
    }

    @MainActor
    private final class ActivityImageView: UIImageView {
        var didMoveToWindowHandler: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            didMoveToWindowHandler?()
        }
    }

    @MainActor
    private final class DisplayLinkTarget: NSObject {
        weak var renderer: AnimatedImageViewRenderer?

        init(renderer: AnimatedImageViewRenderer) {
            self.renderer = renderer
        }

        @objc
        func displayLinkDidFire(_ displayLink: CADisplayLink) {
            renderer?.displayLinkDidFire(displayLink)
        }
    }

    /// Whether an active animated result should play.
    public var playsAnimation: Bool {
        didSet {
            guard playsAnimation != oldValue else { return }
            player?.isPlayRequested = playsAnimation
        }
    }

    public let imageView: UIImageView

    public var contentView: UIView {
        imageView
    }

    private let prefetchByteLimit: UInt
    private(set) var framePool: ImageAnimationFramePool
    private let activityImageView: ActivityImageView
    private let activityContext: ActivityContext

    private(set) var isActive = false
    private var player: ImageAnimationPlayer?
    private var playerToken: PlayerToken?
    private var displayLink: CADisplayLink?
    private var displayLinkTarget: DisplayLinkTarget?

    var hasActiveDisplayLink: Bool {
        displayLink != nil
    }

    /// Use the Pipeline that supplies the images to this renderer.
    public convenience init(
        pipeline: ImagePipeline,
        playsAnimation: Bool = true,
        prefetchByteLimit: UInt = 16 * 1024 * 1024,
    ) {
        self.init(
            playsAnimation: playsAnimation,
            prefetchByteLimit: prefetchByteLimit,
            framePool: pipeline.animationFramePool,
            activityContext: .platform,
        )
    }

    init(
        playsAnimation: Bool = true,
        prefetchByteLimit: UInt = 16 * 1024 * 1024,
        framePool: ImageAnimationFramePool,
        activityContext: ActivityContext,
    ) {
        self.playsAnimation = playsAnimation
        self.prefetchByteLimit = prefetchByteLimit
        self.framePool = framePool
        self.activityContext = activityContext
        let imageView = ActivityImageView()
        self.imageView = imageView
        activityImageView = imageView
        super.init()

        imageView.didMoveToWindowHandler = { [weak self] in
            self?.updatePresentationActivity()
        }
        observeSceneLifecycle()
        updatePresentationActivity()
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        stopPlayer()
    }

    public func display(_ container: ImageContainer) {
        stopPlayer()
        imageView.image = container.image

        let token = PlayerToken()
        guard let player = ImageAnimationPlayer(
            container: container,
            prefetchByteLimit: prefetchByteLimit,
            framePool: framePool,
            onImageChange: { [weak self, token] image in
                guard let self, playerToken === token else { return }
                imageView.image = image
            },
            onRequiresTicksChange: { [weak self, token] requiresTicks in
                guard let self, playerToken === token else { return }
                updateDisplayLink(requiresTicks: requiresTicks)
            },
        ) else {
            return
        }

        playerToken = token
        self.player = player
        player.isPlayRequested = playsAnimation
        player.isActive = isActive
    }

    public func reset() {
        stopPlayer()
        imageView.image = nil
    }

    func setActive(_ isActive: Bool) {
        guard self.isActive != isActive else { return }
        self.isActive = isActive
        player?.isActive = isActive
    }

    private func observeSceneLifecycle() {
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(sceneDidActivate(_:)),
            name: UIScene.didActivateNotification,
            object: nil,
        )
        center.addObserver(
            self,
            selector: #selector(sceneWillDeactivate(_:)),
            name: UIScene.willDeactivateNotification,
            object: nil,
        )
    }

    @objc
    private func sceneDidActivate(_ notification: Notification) {
        updatePresentationActivity(
            for: notification,
            isActive: true,
        )
    }

    @objc
    private func sceneWillDeactivate(_ notification: Notification) {
        updatePresentationActivity(
            for: notification,
            isActive: false,
        )
    }

    private func updatePresentationActivity(
        for notification: Notification,
        isActive: Bool,
    ) {
        guard activityContext.notificationBelongsToScene(
            notification,
            activityImageView,
        ) else {
            return
        }
        setActive(isActive)
    }

    private func updatePresentationActivity() {
        setActive(activityContext.isActive(activityImageView))
    }

    private func updateDisplayLink(requiresTicks: Bool) {
        guard requiresTicks else {
            invalidateDisplayLink()
            return
        }
        guard displayLink == nil else { return }

        let target = DisplayLinkTarget(renderer: self)
        let displayLink = CADisplayLink(
            target: target,
            selector: #selector(DisplayLinkTarget.displayLinkDidFire(_:)),
        )
        displayLink.add(to: .main, forMode: .common)
        displayLinkTarget = target
        self.displayLink = displayLink
    }

    private func displayLinkDidFire(_ displayLink: CADisplayLink) {
        guard let player else {
            invalidateDisplayLink()
            return
        }
        player.tick(at: .seconds(displayLink.timestamp))
    }

    private func stopPlayer() {
        playerToken = nil
        player?.stop()
        player = nil
        invalidateDisplayLink()
    }

    private func invalidateDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        displayLinkTarget = nil
    }
}

extension AnimatedImageViewRenderer: PipelineImageRendering {
    package func bind(to pipeline: ImagePipeline) {
        let pool = pipeline.animationFramePool
        guard framePool !== pool else { return }
        reset()
        framePool = pool
    }
}
#endif
