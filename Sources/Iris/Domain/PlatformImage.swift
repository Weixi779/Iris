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

package extension PlatformImage {
    var rasterByteCount: Int? {
        #if canImport(UIKit)
        guard let bitmap = cgImage else { return nil }
        let (cost, overflow) = bitmap.bytesPerRow.multipliedReportingOverflow(by: bitmap.height)
        return overflow ? nil : cost
        #elseif canImport(AppKit)
        let imageRepresentations = representations
        guard !imageRepresentations.isEmpty else { return nil }
        // AppKit can retain a CGImage in a representation other than
        // NSBitmapImageRep. Resolve a single raster representation through
        // the public CGImage API without depending on its concrete class.
        if imageRepresentations.count == 1,
           let representation = imageRepresentations.first,
           !(representation is NSBitmapImageRep) {
            guard representation.pixelsWide > 0, representation.pixelsHigh > 0,
                  let bitmap = cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { return nil }
            let (cost, overflow) = bitmap.bytesPerRow.multipliedReportingOverflow(by: bitmap.height)
            return overflow ? nil : cost
        }
        var total = 0
        for representation in imageRepresentations {
            guard let bitmap = representation as? NSBitmapImageRep else { return nil }
            let (planeCost, planeOverflow) = bitmap.bytesPerRow.multipliedReportingOverflow(
                by: bitmap.pixelsHigh,
            )
            let (cost, costOverflow) = planeCost.multipliedReportingOverflow(
                by: bitmap.isPlanar ? bitmap.samplesPerPixel : 1,
            )
            let (sum, sumOverflow) = total.addingReportingOverflow(cost)
            guard !planeOverflow, !costOverflow, !sumOverflow, cost > 0 else { return nil }
            total = sum
        }
        return total
        #endif
    }
}
