//
//  PlatformImageCreation.swift
//  Iris
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

import CoreGraphics

func platformImage(
    from image: CGImage,
    scale: CGFloat,
) -> PlatformImage {
    #if canImport(UIKit)
    return PlatformImage(cgImage: image, scale: scale, orientation: .up)
    #elseif canImport(AppKit)
    return PlatformImage(
        cgImage: image,
        size: CGSize(
            width: CGFloat(image.width) / scale,
            height: CGFloat(image.height) / scale,
        ),
    )
    #endif
}
