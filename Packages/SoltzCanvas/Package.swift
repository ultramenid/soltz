// swift-tools-version: 6.2
// SPDX-License-Identifier: AGPL-3.0-only
import PackageDescription

/// The GPU interface's toolkit (docs/gpu-interface.md): a canvas drawn in one Metal pass, its text, shapes, symbols and
/// elements.
let package = Package(
    name: "SoltzCanvas",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "SoltzCanvas", targets: ["SoltzCanvas"]),
        .executable(name: "SoltzCanvasDemo", targets: ["SoltzCanvasDemo"]),
    ],
    targets: [
        .target(name: "SoltzCanvas"),
        // A list scrolled in a window of its own: how the canvas paces its frames, measured (`--scroll`).
        .executableTarget(name: "SoltzCanvasDemo", dependencies: ["SoltzCanvas"]),
        .testTarget(
            name: "SoltzCanvasTests",
            dependencies: ["SoltzCanvas"],
            // shortcut: with Command Line Tools only, the swiftbuild backend does not pass Swift Testing's
            // macro plugin to the compiler; drop this once plain `swift test` finds it unaided.
            swiftSettings: [.unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])]
        ),
    ],
    swiftLanguageModes: [.v6]
)
