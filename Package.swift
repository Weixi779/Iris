// swift-tools-version: 6.4
//
//  Package.swift
//  Iris
//
//  Created by weixi on 2026/8/2.
//  Copyright © 2026 Iris. All rights reserved.
//

import PackageDescription

let package = Package(
    name: "Iris",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
        .tvOS(.v18),
        .watchOS(.v11),
        .visionOS(.v2),
    ],
    products: [
        .library(
            name: "Iris",
            targets: ["Iris"],
        ),
        .library(
            name: "IrisCache",
            targets: ["IrisCache"],
        ),
        .library(
            name: "IrisPresentation",
            targets: ["IrisPresentation"],
        ),
        .library(
            name: "IrisAnimation",
            targets: ["IrisAnimation"],
        ),
    ],
    targets: [
        .target(name: "Iris"),
        .target(
            name: "IrisCache",
            dependencies: ["Iris"],
        ),
        .target(
            name: "IrisPresentation",
            dependencies: ["Iris"],
        ),
        .target(
            name: "IrisAnimation",
            dependencies: ["Iris", "IrisPresentation"],
        ),
        .target(
            name: "IrisTestSupport",
            dependencies: ["Iris"],
            path: "Tests/IrisTestSupport",
        ),
        .testTarget(
            name: "IrisTests",
            dependencies: ["Iris", "IrisTestSupport"],
        ),
        .testTarget(
            name: "IrisCacheTests",
            dependencies: ["Iris", "IrisCache", "IrisTestSupport"],
        ),
        .testTarget(
            name: "IrisPresentationTests",
            dependencies: ["Iris", "IrisCache", "IrisPresentation", "IrisTestSupport"],
        ),
        .testTarget(
            name: "IrisAnimationTests",
            dependencies: [
                "Iris",
                "IrisAnimation",
                "IrisCache",
                "IrisPresentation",
                "IrisTestSupport",
            ],
        ),
    ],
    swiftLanguageModes: [.v6],
)
