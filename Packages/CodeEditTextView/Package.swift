// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "CodeEditTextView",
    platforms: [.macOS("27.0")], // Soltz: SoltzCanvas's, which it draws on
    products: [
        // A Fast, Efficient text view for code.
        .library(
            name: "CodeEditTextView",
            targets: ["CodeEditTextView"]
        ),
    ],
    dependencies: [
        // Text mutation, storage helpers
        .package(
            url: "https://github.com/ChimeHQ/TextStory",
            from: "0.9.0"
        ),
        // Soltz: the GPU canvas it draws on
        .package(path: "../SoltzCanvas"),
        // Useful data structures
        .package(
            url: "https://github.com/apple/swift-collections.git",
            .upToNextMajor(from: "1.0.0")
        )
    ],
    targets: [
        // The main text view target.
        .target(
            name: "CodeEditTextView",
            dependencies: [
                "TextStory",
                .product(name: "Collections", package: "swift-collections"),
                "CodeEditTextViewObjC",
                .product(name: "SoltzCanvas", package: "SoltzCanvas"),
            ]
        ),

        // Soltz: the canvas mode's tests (TextView+Canvas.swift)
        .testTarget(
            name: "CodeEditTextViewTests",
            dependencies: ["CodeEditTextView", .product(name: "SoltzCanvas", package: "SoltzCanvas")],
            // shortcut: with Command Line Tools only, Swift Testing's macro plugin is not passed to the compiler unaided.
            swiftSettings: [.unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])]
        ),

        // ObjC addons
        .target(
            name: "CodeEditTextViewObjC",
            publicHeadersPath: "include"
        ),
    ]
)
