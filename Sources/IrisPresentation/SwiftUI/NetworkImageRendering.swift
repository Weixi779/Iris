//
//  NetworkImageRendering.swift
//  IrisPresentation
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import Iris
import SwiftUI

/// Produces SwiftUI content for a completed image Pipeline result.
///
/// A Renderer decides whether an animated result remains on its immediate
/// image or installs presentation-specific playback. It does not participate
/// in loading, caching, or decoding.
@MainActor
public protocol NetworkImageRendering {
    associatedtype Content: View

    @ViewBuilder
    func content(for container: ImageContainer) -> Content
}

/// The default Renderer, which displays only the Container's immediate image.
///
/// Animated Containers intentionally remain still. Import `IrisAnimation` and
/// use `AnimatedNetworkImageRenderer` to opt into playback.
@MainActor
public struct StaticNetworkImageRenderer: NetworkImageRendering {
    public init() {}

    public func content(for container: ImageContainer) -> some View {
        NetworkImagePlatformView(image: container.image)
    }
}

@MainActor
package struct NetworkImagePlatformView: View {
    @Environment(\.networkImageIsResizable) private var isResizable
    package let image: PlatformImage

    package init(image: PlatformImage) {
        self.image = image
    }

    package var body: some View {
        if isResizable {
            platformImage.resizable()
        } else {
            platformImage
        }
    }

    private var platformImage: Image {
        #if canImport(UIKit)
        Image(uiImage: image)
        #elseif canImport(AppKit)
        Image(nsImage: image)
        #endif
    }
}

extension EnvironmentValues {
    @Entry var networkImageIsResizable = false
}
