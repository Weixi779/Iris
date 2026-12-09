//
//  AnimatedNetworkImageRenderer.swift
//  IrisAnimation
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import Iris
import IrisPresentation
import SwiftUI

/// A SwiftUI Renderer that plays animated Containers when active.
///
/// Poster Containers use the same path and remain static. Set
/// `playsAnimation` to `false` to preserve the current displayed image without
/// imposing an application-wide Reduce Motion policy.
@MainActor
public struct AnimatedNetworkImageRenderer: NetworkImageRendering {
    public var playsAnimation: Bool
    public var prefetchByteLimit: UInt
    private(set) var framePool: ImageAnimationFramePool

    /// Use the Pipeline that supplies the images to this renderer.
    public init(
        pipeline: ImagePipeline,
        playsAnimation: Bool = true,
        prefetchByteLimit: UInt = 16 * 1024 * 1024,
    ) {
        self.init(
            framePool: pipeline.animationFramePool,
            playsAnimation: playsAnimation,
            prefetchByteLimit: prefetchByteLimit,
        )
    }

    init(
        framePool: ImageAnimationFramePool,
        playsAnimation: Bool = true,
        prefetchByteLimit: UInt = 16 * 1024 * 1024,
    ) {
        self.playsAnimation = playsAnimation
        self.prefetchByteLimit = prefetchByteLimit
        self.framePool = framePool
    }

    public func content(for container: ImageContainer) -> some View {
        AnimatedNetworkImageContent(
            container: container,
            playsAnimation: playsAnimation,
            prefetchByteLimit: prefetchByteLimit,
            framePool: framePool,
        )
        .id(
            AnimatedNetworkImageContentIdentity(
                container: container,
                prefetchByteLimit: prefetchByteLimit,
                framePool: framePool,
            ),
        )
    }
}

extension AnimatedNetworkImageRenderer: PipelineImageRendering {
    package mutating func bind(to pipeline: ImagePipeline) {
        framePool = pipeline.animationFramePool
    }
}

public extension NetworkImage where Renderer == AnimatedNetworkImageRenderer {
    /// Lets the rendered image and animation frames resize to the proposed layout size.
    func resizable() -> Self {
        withResizableImage()
    }
}

struct AnimatedNetworkImageContentIdentity: Hashable {
    let image: ObjectIdentifier
    private let animation: ObjectIdentifier?
    let prefetchByteLimit: UInt
    private let framePool: ObjectIdentifier

    init(
        container: ImageContainer,
        prefetchByteLimit: UInt,
        framePool: ImageAnimationFramePool,
    ) {
        image = ObjectIdentifier(container.image)
        animation = container.animation?.instanceIdentity
        self.prefetchByteLimit = prefetchByteLimit
        self.framePool = ObjectIdentifier(framePool)
    }
}

@MainActor
private struct AnimatedNetworkImageContent: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    @StateObject private var model: NetworkImagePresentationModel

    let playsAnimation: Bool

    init(
        container: ImageContainer,
        playsAnimation: Bool,
        prefetchByteLimit: UInt,
        framePool: ImageAnimationFramePool,
    ) {
        self.playsAnimation = playsAnimation
        _model = StateObject(
            wrappedValue: NetworkImagePresentationModel(
                container: container,
                prefetchByteLimit: prefetchByteLimit,
                framePool: framePool,
            ),
        )
    }

    var body: some View {
        TimelineView(.animation(paused: !model.requiresTicks)) { context in
            NetworkImagePlatformView(image: model.image)
                .onChange(of: context.date) {
                    model.tick()
                }
        }
        .onChange(of: playsAnimation) {
            updatePlayback()
        }
        .onAppear {
            isVisible = true
            updatePlayback()
        }
        .onDisappear {
            isVisible = false
            updatePlayback()
        }
        .onChange(of: scenePhase) {
            updatePlayback()
        }
    }

    private func updatePlayback() {
        model.updatePlayback(
            isPlayRequested: playsAnimation,
            isActive: isVisible && scenePhase == .active,
        )
    }
}

@MainActor
final class NetworkImagePresentationModel: ObservableObject {
    @Published private(set) var image: PlatformImage
    @Published private(set) var requiresTicks = false

    private let clock: ContinuousClock
    private let clockOrigin: ContinuousClock.Instant
    private var player: ImageAnimationPlayer?

    init(
        container: ImageContainer,
        prefetchByteLimit: UInt,
        framePool: ImageAnimationFramePool,
    ) {
        let clock = ContinuousClock()
        self.clock = clock
        clockOrigin = clock.now
        image = container.image
        player = nil
        player = ImageAnimationPlayer(
            container: container,
            prefetchByteLimit: prefetchByteLimit,
            framePool: framePool,
            onImageChange: { [weak self] image in
                self?.receive(image)
            },
            onRequiresTicksChange: { [weak self] requiresTicks in
                self?.receive(requiresTicks: requiresTicks)
            },
        )
    }

    isolated deinit {
        player?.stop()
    }

    func updatePlayback(
        isPlayRequested: Bool,
        isActive: Bool,
    ) {
        guard let player else { return }
        player.isPlayRequested = isPlayRequested
        player.isActive = isActive
        receive(requiresTicks: player.requiresTicks)
    }

    func tick() {
        guard let player else { return }
        player.tick(at: clockOrigin.duration(to: clock.now))
        receive(requiresTicks: player.requiresTicks)
    }

    private func receive(_ image: PlatformImage) {
        guard self.image !== image else { return }
        self.image = image
    }

    private func receive(requiresTicks: Bool) {
        guard self.requiresTicks != requiresTicks else { return }
        self.requiresTicks = requiresTicks
    }
}
