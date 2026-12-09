//
//  AnimatedImageViewRendererTests.swift
//  IrisAnimationTests
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

#if canImport(UIKit) && !os(watchOS)
@testable import Iris
@testable import IrisAnimation
import IrisTestSupport
import SwiftUI
import Testing
import UIKit

@MainActor
@Suite("UIKit animated image renderer", .timeLimit(.minutes(1)))
struct AnimatedImageViewRendererTests {
    private let pipeline = ImagePipeline(networkClient: URLSessionClient())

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
            framePool: pipeline.animationFramePool,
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
        let renderer = AnimatedImageViewRenderer(pipeline: pipeline)

        renderer.display(
            ImageContainer(image: poster),
        )

        #expect(renderer.imageView.image === poster)
        #expect(!renderer.hasActiveDisplayLink)
    }

    @Test("UIKit and SwiftUI coalesce a frame in the same configured pool without retaining it")
    func sharesFramePoolWithSwiftUI() async throws {
        let poster = try TestImageFactory.platformImage()
        let frame = try TestImageFactory.platformImage(width: 2)
        let frameReader = ControlledAnimationFrameReader(frames: [frame, frame])
        var animation = try ImageAnimation(
            frameDurations: [.seconds(1), .seconds(1)],
            repetition: .infinite,
            estimatedDecodedByteCount: { _ in 8 },
        ) {
            frameReader
        }
        animation.sharesDecodedFrames = true
        let container = ImageContainer(image: poster, animation: animation)
        let memory = try ImageMemoryConfiguration(animationFrames: .bytes(0))
        var joinedWaiters = 0
        let pool = ImageAnimationFramePool(byteLimit: memory.animationFrameByteLimit) {
            joinedWaiters += 1
        }

        let uiKit = AnimatedImageViewRenderer(prefetchByteLimit: 0, framePool: pool, activityContext: .platform)
        let swiftUI = AnimatedNetworkImageRenderer(framePool: pool, prefetchByteLimit: 0)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 80, height: 80))
        defer {
            uiKit.reset()
            window.isHidden = true
            window.rootViewController = nil
        }

        uiKit.display(container)
        uiKit.setActive(true)
        await frameReader.waitUntilRequestStarted()

        window.rootViewController = UIHostingController(
            rootView: swiftUI.content(for: container).environment(\.scenePhase, .active),
        )
        window.isHidden = false
        // Allow the hosted SwiftUI view to appear while UIKit's decode is still in flight.
        for _ in 0..<200 where joinedWaiters < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(joinedWaiters == 2)
        #expect(await frameReader.requestCount == 1)
        await frameReader.releaseRequests()
        await yieldUntil { uiKit.imageView.image === frame }

        #expect(uiKit.imageView.image === frame)
        #expect(pool.retainedByteCount == 0)
    }

    @Test("Animation starts from frame zero and reset releases the clock")
    func animationCreatesAndReleasesDisplayLink() async throws {
        let poster = try TestImageFactory.platformImage(width: 1)
        let frame0 = try TestImageFactory.platformImage(width: 2)
        let frame1 = try TestImageFactory.platformImage(width: 3)
        let frameReader = ControlledAnimationFrameReader(
            frames: [
                frame0,
                frame1,
            ],
        )
        let renderer = AnimatedImageViewRenderer(pipeline: pipeline)
        let container = try animatedContainer(
            poster: poster,
            frameReader: frameReader,
        )

        renderer.display(container)
        #expect(renderer.imageView.image === poster)
        #expect(!renderer.hasActiveDisplayLink)

        renderer.setActive(true)
        await frameReader.waitUntilRequestStarted()
        await frameReader.releaseRequests()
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
        let frameReader = ControlledAnimationFrameReader(
            frames: [
                frame0,
                frame0,
            ],
        )
        let renderer = AnimatedImageViewRenderer(pipeline: pipeline, playsAnimation: false)
        renderer.setActive(true)

        renderer.display(
            try animatedContainer(
                poster: poster,
                frameReader: frameReader,
            ),
        )
        for _ in 0..<10 {
            await Task.yield()
        }

        #expect(renderer.imageView.image === poster)
        #expect(!renderer.hasActiveDisplayLink)
        #expect(await frameReader.requestCount == 0)
    }

    @Test("A replaced animation cannot overwrite the new poster")
    func replacementRejectsLateFrame() async throws {
        let oldPoster = try TestImageFactory.platformImage(width: 1)
        let lateFrame = try TestImageFactory.platformImage(width: 2)
        let replacement = try TestImageFactory.platformImage(width: 3)
        let frameReader = ControlledAnimationFrameReader(
            frames: [
                lateFrame,
                lateFrame,
            ],
        )
        let renderer = AnimatedImageViewRenderer(pipeline: pipeline)

        renderer.display(
            try animatedContainer(
                poster: oldPoster,
                frameReader: frameReader,
            ),
        )
        renderer.setActive(true)
        await frameReader.waitUntilRequestStarted()

        renderer.display(
            ImageContainer(image: replacement),
        )
        await frameReader.releaseRequests()
        await frameReader.waitUntilRequestCompleted()
        await Task.yield()

        #expect(renderer.imageView.image === replacement)
        #expect(!renderer.hasActiveDisplayLink)
    }

    @Test("The weak display-link proxy does not retain its renderer")
    func displayLinkDoesNotRetainRenderer() async throws {
        let poster = try TestImageFactory.platformImage(width: 1)
        let frame0 = try TestImageFactory.platformImage(width: 2)
        let frameReader = ControlledAnimationFrameReader(
            frames: [
                frame0,
                frame0,
            ],
        )
        await frameReader.releaseRequests()

        weak var weakRenderer: AnimatedImageViewRenderer?
        var renderer: AnimatedImageViewRenderer? = AnimatedImageViewRenderer(pipeline: pipeline)
        weakRenderer = renderer
        renderer?.display(
            try animatedContainer(
                poster: poster,
                frameReader: frameReader,
            ),
        )
        renderer?.setActive(true)
        await frameReader.waitUntilRequestStarted()
        await yieldUntil {
            renderer?.hasActiveDisplayLink == true
        }
        #expect(renderer?.hasActiveDisplayLink == true)

        renderer = nil

        #expect(weakRenderer == nil)
    }

    private func animatedContainer(
        poster: PlatformImage,
        frameReader: ControlledAnimationFrameReader,
    ) throws -> ImageContainer {
        let animation = try ImageAnimation(
            frameDurations: [.milliseconds(100), .milliseconds(100)],
            repetition: .infinite,
            estimatedDecodedByteCount: { _ in 4 },
        ) {
            frameReader
        }
        return ImageContainer(
            image: poster,
            animation: animation,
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

private actor ControlledAnimationFrameReader: ImageFrameReader {
    private let frames: [PlatformImage]
    private let started = AnimationTestGate()
    private let release = AnimationTestGate()
    private let completed = AnimationTestGate()

    private(set) var requestCount = 0

    init(frames: [PlatformImage]) {
        self.frames = frames
    }

    func frame(at index: Int) async throws -> PlatformImage {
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
