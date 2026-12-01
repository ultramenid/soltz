// swift-tools-version: 6.2
// SPDX-License-Identifier: AGPL-3.0-only
import PackageDescription

let package = Package(
    name: "SoltzTerminal",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "SoltzTerminal", targets: ["SoltzTerminal"]),
        .executable(name: "SoltzTerminalDemo", targets: ["SoltzTerminalDemo"]),
    ],
    dependencies: [
        .package(path: "../SoltzRender"),
        .package(path: "../SoltzVT"),
    ],
    targets: [
        .target(
            name: "SoltzTerminal",
            dependencies: ["SoltzRender", "SoltzVT"]
        ),
        .executableTarget(name: "SoltzTerminalDemo", dependencies: ["SoltzTerminal"]),
        .testTarget(
            name: "SoltzTerminalTests",
            dependencies: ["SoltzTerminal"],
            // shortcut: with Command Line Tools only, the swiftbuild backend does not pass Swift Testing's
            // macro plugin to the compiler; drop this once plain `swift test` finds it unaided.
            swiftSettings: [.unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])]
        ),
    ],
    swiftLanguageModes: [.v6]
)
