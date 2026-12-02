// swift-tools-version: 5.9
// SPDX-License-Identifier: AGPL-3.0-only
import PackageDescription

// The languages the code editor colours (CodeEditSourceEditor). Their grammars and highlight queries are
// TreeSitterLanguages' (MIT), and a few their own repositories' (MIT or Apache-2.0), put in Grammars/ and
// Sources/SoltzLanguages/Queries/ by scripts/fetch-grammars.sh. Which language is written inside which (a page's script,
// a template's code) is Injections/, written here.
// The same list as that script's `languages`.
let grammars = [
    "Astro", "Bash", "Bicep", "Blade", "C", "CMake", "CPP", "CSharp", "CSS", "SCSS", "Dart", "Diff", "Dockerfile", "Elixir",
    "Elm", "EmbeddedTemplate", "Glimmer", "Go", "GraphQL", "HCL", "HTML", "Haskell", "INI", "JSON", "JSON5", "Java",
    "JavaScript", "Julia", "Kotlin", "LaTeX", "Liquid", "Lua", "Make", "Markdown", "Nix", "ObjectiveC", "OCaml", "PHP",
    "PHPOnly", "Pascal", "Perl", "Prisma", "Proto", "Pug", "Python", "R", "Ruby", "Rust", "SQL", "Sass", "Scala", "Svelte",
    "Swift", "TOML", "TSX", "Twig", "TypeScript", "Vue", "XML", "YAML", "Zig",
]

let package = Package(
    name: "SoltzLanguages",
    platforms: [.macOS(.v13)],
    products: [.library(name: "SoltzLanguages", targets: ["SoltzLanguages"])],
    dependencies: [.package(url: "https://github.com/ChimeHQ/SwiftTreeSitter.git", exact: "0.25.0")],
    targets: grammars.map { .target(name: "TreeSitter\($0)", path: "Grammars/TreeSitter\($0)", cSettings: [.headerSearchPath("src")]) } + [
        .target(
            name: "SoltzLanguages",
            dependencies: [.product(name: "SwiftTreeSitter", package: "SwiftTreeSitter")] + grammars.map { .target(name: "TreeSitter\($0)") },
            resources: [.copy("Queries"), .copy("Injections")]
        ),
        .testTarget(name: "SoltzLanguagesTests", dependencies: ["SoltzLanguages"]),
    ]
)
