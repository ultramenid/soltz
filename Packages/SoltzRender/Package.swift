// swift-tools-version: 6.2
// SPDX-License-Identifier: AGPL-3.0-only
import PackageDescription

let package = Package(
    name: "SoltzRender",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "SoltzRender", targets: ["SoltzRender"]),
        .executable(name: "SoltzRenderDemo", targets: ["SoltzRenderDemo"]),
    ],
    dependencies: [
        .package(path: "../SoltzVT"),
    ],
    targets: [
        // Fonts: the font a terminal is drawn in when none is named, put there by scripts/build-vt.sh.
        .target(name: "SoltzRender", dependencies: ["SoltzVT"], resources: [.copy("Fonts")]),
        .executableTarget(name: "SoltzRenderDemo", dependencies: ["SoltzRender"]),
        .testTarget(
            name: "SoltzRenderTests",
            dependencies: ["SoltzRender"],
            // shortcut: with Command Line Tools only, the swiftbuild backend does not pass Swift Testing's
            // macro plugin to the compiler; drop this once plain `swift test` finds it unaided.
            swiftSettings: [.unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])]
        ),
    ],
    swiftLanguageModes: [.v6]
)
