//
//  PlatformImage.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

#if canImport(UIKit)
import UIKit

public typealias PlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit

public typealias PlatformImage = NSImage
#else
#error("Iris requires UIKit or AppKit.")
#endif
