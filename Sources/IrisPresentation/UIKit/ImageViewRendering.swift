//
//  ImageViewRendering.swift
//  IrisPresentation
//
//  Created by weixi on 2026/8/10.
//

#if canImport(UIKit) && !os(watchOS)
import Iris
import UIKit

/// Presents decoded image containers inside a stable UIKit view.
///
/// A renderer instance belongs to one `NetworkImageView` at a time. Use a new
/// renderer instance for each host view.
@MainActor
public protocol ImageViewRendering: AnyObject {
    /// The stable view installed by the host.
    var contentView: UIView { get }

    /// Replaces the currently presented image container.
    func display(_ container: ImageContainer)

    /// Stops presentation work and clears the currently presented image.
    func reset()

    /// Updates whether the host can actively present animated content.
    func setActive(_ isActive: Bool)
}

@MainActor
final class StaticImageViewRenderer: ImageViewRendering {
    let imageView = UIImageView()

    var contentView: UIView {
        imageView
    }

    func display(_ container: ImageContainer) {
        imageView.image = container.image
    }

    func reset() {
        imageView.image = nil
    }

    func setActive(_ isActive: Bool) {}
}
#endif
