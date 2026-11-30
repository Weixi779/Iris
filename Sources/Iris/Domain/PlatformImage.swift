//
//  PlatformImage.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

#if canImport(UIKit)
import UIKit

public typealias PlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit

public typealias PlatformImage = NSImage
#else
#error("Iris requires UIKit or AppKit.")
#endif

extension PlatformImage {
    var isStandardPlatformAnimation: Bool {
        #if canImport(UIKit)
        images != nil
        #elseif canImport(AppKit)
        representations.contains { representation in
            guard let bitmap = representation as? NSBitmapImageRep else { return false }
            let frameCount = bitmap.value(forProperty: .frameCount) as? NSNumber
            return (frameCount?.intValue ?? 1) > 1
        }
        #endif
    }
}
