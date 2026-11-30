//
//  PixelSize.swift
//  Iris
//
//  Created by weixi on 2026/8/10.
//  Copyright © 2026 Iris. All rights reserved.
//

/// A validated size expressed in whole pixels.
public struct PixelSize: Hashable, Sendable {
    public let width: UInt64
    public let height: UInt64

    public init(
        width: UInt64,
        height: UInt64,
    ) throws(PixelSizeError) {
        guard width > 0, height > 0 else {
            throw .zeroDimension
        }
        self.width = width
        self.height = height
    }

    init(validWidth width: UInt64, height: UInt64) {
        precondition(
            width > 0 && height > 0,
            "PixelSize dimensions must be positive",
        )
        self.width = width
        self.height = height
    }
}

public enum PixelSizeError: Error, Equatable, Sendable {
    case zeroDimension
}
