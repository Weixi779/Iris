//
//  PlatformImage.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

import CoreGraphics

#if canImport(UIKit)
import UIKit

public typealias PlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit

public typealias PlatformImage = NSImage
#else
#error("Iris requires UIKit or AppKit.")
#endif

func platformImage(
    from image: CGImage,
    scale: CGFloat
) -> PlatformImage {
    #if canImport(UIKit)
    return PlatformImage(cgImage: image, scale: scale, orientation: .up)
    #elseif canImport(AppKit)
    return PlatformImage(
        cgImage: image,
        size: CGSize(
            width: CGFloat(image.width) / scale,
            height: CGFloat(image.height) / scale
        )
    )
    #endif
}
