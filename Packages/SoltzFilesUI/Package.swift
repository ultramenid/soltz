// swift-tools-version: 6.0
// SPDX-License-Identifier: AGPL-3.0-only
import PackageDescription

let package = Package(
    name: "SoltzFilesUI",
    platforms: [.macOS("27.0")],
    products: [.library(name: "SoltzFilesUI", targets: ["SoltzFilesUI"])],
    dependencies: [.package(path: "../SoltzCanvas")],
    targets: [
        .target(name: "SoltzFilesUI", dependencies: [.product(name: "SoltzCanvas", package: "SoltzCanvas")]),
        .testTarget(
            name: "SoltzFilesUITests",
            dependencies: ["SoltzFilesUI"],
            // shortcut: with Command Line Tools only, swiftbuild does not hand Swift Testing's macro plugin
            // to the compiler; drop this once plain `swift test` finds it unaided.
            swiftSettings: [.unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])]
        ),
    ]
)
