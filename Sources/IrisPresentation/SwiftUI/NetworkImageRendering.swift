//
//  NetworkImageRendering.swift
//  IrisPresentation
//
//  Created by weixi on 2026/8/10.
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
/// Animated Containers intentionally remain still. Use
/// ``AnimatedNetworkImageRenderer`` to opt into playback.
@MainActor
public struct StaticNetworkImageRenderer: NetworkImageRendering {
    public init() {}

    public func content(for container: ImageContainer) -> some View {
        NetworkImagePlatformView(image: container.image)
    }
}

@MainActor
struct NetworkImagePlatformView: View {
    let image: PlatformImage

    var body: some View {
        #if canImport(UIKit)
        Image(uiImage: image)
        #elseif canImport(AppKit)
        Image(nsImage: image)
        #endif
    }
}
