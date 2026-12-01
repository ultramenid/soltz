// swift-tools-version: 6.2
// SPDX-License-Identifier: AGPL-3.0-only
import PackageDescription

let package = Package(
    name: "SoltzVT",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "SoltzVT", targets: ["SoltzVT"]),
    ],
    targets: [
        // Ghostty's terminal-state library, built from pinned source by scripts/build-vt.sh (not in the repository).
        .binaryTarget(name: "GhosttyVt", path: "GhosttyVt.xcframework"),
        .target(name: "SoltzVT", dependencies: ["GhosttyVt"]),
        .testTarget(
            name: "SoltzVTTests",
            dependencies: ["SoltzVT"],
            // shortcut: with Command Line Tools only, the swiftbuild backend does not pass Swift Testing's
            // macro plugin to the compiler; drop this once plain `swift test` finds it unaided.
            swiftSettings: [.unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])]
        ),
    ],
    swiftLanguageModes: [.v6]
)
