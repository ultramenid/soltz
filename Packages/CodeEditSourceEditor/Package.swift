// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "CodeEditSourceEditor",
    platforms: [.macOS("27.0")], // Soltz: its text view's, which draws on SoltzCanvas
    products: [
        // A source editor with useful features for code editing.
        .library(
            name: "CodeEditSourceEditor",
            targets: ["CodeEditSourceEditor"]
        )
    ],
    dependencies: [
        // A fast, efficient, text view for code.
        .package(path: "../CodeEditTextView"),
        // The languages it colours: Soltz's own (CodeEditLanguages carries no licence)
        .package(path: "../SoltzLanguages"),
        // Soltz: the GPU canvas its gutter draws on
        .package(path: "../SoltzCanvas"),
        // Rules for indentation, pair completion, whitespace
        .package(
            url: "https://github.com/ChimeHQ/TextFormation",
            from: "0.8.2"
        )
    ],
    targets: [
        // Soltz: the canvas mode's tests (GutterView+Canvas.swift)
        .testTarget(
            name: "CodeEditSourceEditorTests",
            dependencies: ["CodeEditSourceEditor", "CodeEditTextView", "SoltzLanguages", .product(name: "SoltzCanvas", package: "SoltzCanvas")],
            // shortcut: with Command Line Tools only, Swift Testing's macro plugin is not passed to the compiler unaided.
            swiftSettings: [.unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])]
        ),
        // A source editor with useful features for code editing.
        .target(
            name: "CodeEditSourceEditor",
            dependencies: [
                "CodeEditTextView",
                "SoltzLanguages",
                "TextFormation",
                .product(name: "SoltzCanvas", package: "SoltzCanvas"),
            ]
        ),
    ]
)
