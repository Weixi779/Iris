// swift-tools-version: 6.2
//
//  Package.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//

import PackageDescription

let package = Package(
    name: "Iris",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
        .tvOS(.v16),
        .watchOS(.v9),
        .visionOS(.v1),
    ],
    products: [
        .library(
            name: "Iris",
            targets: ["Iris"]
        ),
    ],
    targets: [
        .target(name: "Iris"),
        .testTarget(
            name: "IrisTests",
            dependencies: ["Iris"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
