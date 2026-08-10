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
        .library(
            name: "IrisCache",
            targets: ["IrisCache"]
        ),
        .library(
            name: "IrisPresentation",
            targets: ["IrisPresentation"]
        ),
    ],
    targets: [
        .target(name: "Iris"),
        .target(
            name: "IrisCache",
            dependencies: ["Iris"]
        ),
        .target(
            name: "IrisPresentation",
            dependencies: ["Iris"]
        ),
        .testTarget(
            name: "IrisTests",
            dependencies: ["Iris", "IrisCache", "IrisPresentation"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
