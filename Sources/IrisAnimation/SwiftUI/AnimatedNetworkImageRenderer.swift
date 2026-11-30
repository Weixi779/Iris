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

    public init(
        playsAnimation: Bool = true,
        prefetchByteLimit: UInt = 16 * 1024 * 1024,
    ) {
        self.playsAnimation = playsAnimation
        self.prefetchByteLimit = prefetchByteLimit
    }

    public func content(for container: ImageContainer) -> some View {
        AnimatedNetworkImageContent(
            container: container,
            playsAnimation: playsAnimation,
            prefetchByteLimit: prefetchByteLimit,
        )
        .id(
            AnimatedNetworkImageContentIdentity(
                container: container,
                prefetchByteLimit: prefetchByteLimit,
            ),
        )
    }
}

struct AnimatedNetworkImageContentIdentity: Hashable {
    private enum Animation: Hashable {
        case poster
        case animated(ObjectIdentifier)
    }

    let image: ObjectIdentifier
    private let animation: Animation
    let prefetchByteLimit: UInt

    init(
        container: ImageContainer,
        prefetchByteLimit: UInt,
    ) {
        image = ObjectIdentifier(container.image)
        animation = switch container.animation {
        case .poster:
            .poster
        case let .animated(source):
            .animated(source.instanceIdentity)
        }
        self.prefetchByteLimit = prefetchByteLimit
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
    ) {
        self.playsAnimation = playsAnimation
        _model = StateObject(
            wrappedValue: NetworkImagePresentationModel(
                container: container,
                prefetchByteLimit: prefetchByteLimit,
            ),
        )
    }

    var body: some View {
        TimelineView(.animation(paused: !model.requiresTicks)) { context in
            NetworkImagePlatformView(image: model.image)
                .networkImageOnChange(of: context.date) { _ in
                    model.tick()
                }
        }
        .networkImageOnChange(of: playsAnimation) { _ in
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
        .networkImageOnChange(of: scenePhase) { _ in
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
private extension View {
    @ViewBuilder
    func networkImageOnChange<Value: Equatable>(
        of value: Value,
        perform action: @escaping (Value) -> Void,
    ) -> some View {
        if #available(
            iOS 17.0,
            macOS 14.0,
            tvOS 17.0,
            watchOS 10.0,
            visionOS 1.0,
            *
        ) {
            onChange(of: value) { _, newValue in
                action(newValue)
            }
        } else {
            onChange(of: value, perform: action)
        }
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
    ) {
        let clock = ContinuousClock()
        self.clock = clock
        clockOrigin = clock.now
        image = container.image
        player = nil
        player = ImageAnimationPlayer(
            container: container,
            prefetchByteLimit: prefetchByteLimit,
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
