//
//  AnimatedImageViewRendererTests.swift
//  IrisAnimationTests
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

#if canImport(UIKit) && !os(watchOS)
import Iris
@testable import IrisAnimation
import IrisTestSupport
import Testing
import UIKit

@MainActor
@Suite("UIKit animated image renderer", .timeLimit(.minutes(1)))
struct AnimatedImageViewRendererTests {
    @Test("Window attachment and scoped activity notifications drive activity")
    func windowActivityRouting() {
        let sceneToken = NSObject()
        let activityContext = AnimatedImageViewRenderer.ActivityContext(
            isActive: { $0.window != nil },
            notificationBelongsToScene: { notification, view in
                notification.object as AnyObject? === sceneToken
                    && view.window != nil
            },
        )
        let window = UIWindow(
            frame: CGRect(x: 0, y: 0, width: 1, height: 1),
        )
        let rootViewController = UIViewController()
        let renderer = AnimatedImageViewRenderer(
            activityContext: activityContext,
        )
        window.rootViewController = rootViewController
        window.isHidden = false

        defer {
            renderer.contentView.removeFromSuperview()
            window.isHidden = true
            window.rootViewController = nil
        }

        rootViewController.view.addSubview(renderer.contentView)
        #expect(renderer.isActive)

        NotificationCenter.default.post(
            name: UIScene.willDeactivateNotification,
            object: NSObject(),
        )
        #expect(renderer.isActive)

        NotificationCenter.default.post(
            name: UIScene.willDeactivateNotification,
            object: sceneToken,
        )
        #expect(!renderer.isActive)

        NotificationCenter.default.post(
            name: UIScene.didActivateNotification,
            object: sceneToken,
        )
        #expect(renderer.isActive)

        renderer.contentView.removeFromSuperview()
        #expect(!renderer.isActive)

        NotificationCenter.default.post(
            name: UIScene.didActivateNotification,
            object: sceneToken,
        )
        #expect(!renderer.isActive)
    }

    @Test("A poster is displayed without creating a platform clock")
    func posterDoesNotCreateDisplayLink() throws {
        let poster = try TestImageFactory.platformImage()
        let renderer = AnimatedImageViewRenderer()

        renderer.display(
            ImageContainer(image: poster, animation: .poster),
        )

        #expect(renderer.imageView.image === poster)
        #expect(!renderer.hasActiveDisplayLink)
    }

    @Test("Animation starts from frame zero and reset releases the clock")
    func animationCreatesAndReleasesDisplayLink() async throws {
        let poster = try TestImageFactory.platformImage(width: 1)
        let frame0 = try TestImageFactory.platformImage(width: 2)
        let frame1 = try TestImageFactory.platformImage(width: 3)
        let session = ControlledAnimationSession(
            frames: [
                ImageAnimationFrame(image: frame0),
                ImageAnimationFrame(image: frame1),
            ],
        )
        let renderer = AnimatedImageViewRenderer()
        let container = try animatedContainer(
            poster: poster,
            session: session,
        )

        renderer.display(container)
        #expect(renderer.imageView.image === poster)
        #expect(!renderer.hasActiveDisplayLink)

        renderer.setActive(true)
        await session.waitUntilRequestStarted()
        await session.releaseRequests()
        await yieldUntil {
            renderer.imageView.image === frame0
                && renderer.hasActiveDisplayLink
        }

        #expect(renderer.imageView.image === frame0)
        #expect(renderer.hasActiveDisplayLink)

        renderer.reset()

        #expect(renderer.imageView.image == nil)
        #expect(!renderer.hasActiveDisplayLink)
    }

    @Test("Disabled playback does not request frame zero while active")
    func disabledPlaybackDoesNotStartAnimation() async throws {
        let poster = try TestImageFactory.platformImage(width: 1)
        let frame0 = try TestImageFactory.platformImage(width: 2)
        let session = ControlledAnimationSession(
            frames: [
                ImageAnimationFrame(image: frame0),
                ImageAnimationFrame(image: frame0),
            ],
        )
        let renderer = AnimatedImageViewRenderer(playsAnimation: false)
        renderer.setActive(true)

        renderer.display(
            try animatedContainer(
                poster: poster,
                session: session,
            ),
        )
        for _ in 0..<10 {
            await Task.yield()
        }

        #expect(renderer.imageView.image === poster)
        #expect(!renderer.hasActiveDisplayLink)
        #expect(await session.requestCount == 0)
    }

    @Test("A replaced animation cannot overwrite the new poster")
    func replacementRejectsLateFrame() async throws {
        let oldPoster = try TestImageFactory.platformImage(width: 1)
        let lateFrame = try TestImageFactory.platformImage(width: 2)
        let replacement = try TestImageFactory.platformImage(width: 3)
        let session = ControlledAnimationSession(
            frames: [
                ImageAnimationFrame(image: lateFrame),
                ImageAnimationFrame(image: lateFrame),
            ],
        )
        let renderer = AnimatedImageViewRenderer()

        renderer.display(
            try animatedContainer(
                poster: oldPoster,
                session: session,
            ),
        )
        renderer.setActive(true)
        await session.waitUntilRequestStarted()

        renderer.display(
            ImageContainer(image: replacement, animation: .poster),
        )
        await session.releaseRequests()
        await session.waitUntilRequestCompleted()
        await Task.yield()

        #expect(renderer.imageView.image === replacement)
        #expect(!renderer.hasActiveDisplayLink)
    }

    @Test("The weak display-link proxy does not retain its renderer")
    func displayLinkDoesNotRetainRenderer() async throws {
        let poster = try TestImageFactory.platformImage(width: 1)
        let frame0 = try TestImageFactory.platformImage(width: 2)
        let session = ControlledAnimationSession(
            frames: [
                ImageAnimationFrame(image: frame0),
                ImageAnimationFrame(image: frame0),
            ],
        )
        await session.releaseRequests()

        weak var weakRenderer: AnimatedImageViewRenderer?
        var renderer: AnimatedImageViewRenderer? = AnimatedImageViewRenderer()
        weakRenderer = renderer
        renderer?.display(
            try animatedContainer(
                poster: poster,
                session: session,
            ),
        )
        renderer?.setActive(true)
        await session.waitUntilRequestStarted()
        await yieldUntil {
            renderer?.hasActiveDisplayLink == true
        }
        #expect(renderer?.hasActiveDisplayLink == true)

        renderer = nil

        #expect(weakRenderer == nil)
    }

    private func animatedContainer(
        poster: PlatformImage,
        session: ControlledAnimationSession,
    ) throws -> ImageContainer {
        let source = try AnyImageAnimationSource(
            RendererAnimationSource(session: session),
        )
        return ImageContainer(
            image: poster,
            animation: .animated(source),
        )
    }

    private func yieldUntil(
        _ condition: @MainActor () -> Bool,
    ) async {
        for _ in 0..<100 where !condition() {
            await Task.yield()
        }
    }
}

private struct RendererAnimationSource: ImageAnimationSource {
    let frameDurations: [Duration] = [
        .milliseconds(100),
        .milliseconds(100),
    ]
    let repetition = ImageAnimationRepetition.infinite
    let session: ControlledAnimationSession

    func estimatedDecodedByteCount(at index: Int) -> Int? {
        4
    }

    func makeSession() -> any ImageAnimationSession {
        session
    }
}

private actor ControlledAnimationSession: ImageAnimationSession {
    private let frames: [ImageAnimationFrame]
    private let started = AnimationTestGate()
    private let release = AnimationTestGate()
    private let completed = AnimationTestGate()

    private(set) var requestCount = 0

    init(frames: [ImageAnimationFrame]) {
        self.frames = frames
    }

    func frame(at index: Int) async throws -> ImageAnimationFrame {
        requestCount += 1
        await started.open()
        await release.wait()
        await completed.open()
        return frames[index]
    }

    nonisolated func waitUntilRequestStarted() async {
        await started.wait()
    }

    nonisolated func releaseRequests() async {
        await release.open()
    }

    nonisolated func waitUntilRequestCompleted() async {
        await completed.wait()
    }
}

private actor AnimationTestGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        guard !isOpen else { return }
        isOpen = true
        let waiters = waiters
        self.waiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            if isOpen {
                continuation.resume()
            } else {
                waiters.append(continuation)
            }
        }
    }
}
#endif
