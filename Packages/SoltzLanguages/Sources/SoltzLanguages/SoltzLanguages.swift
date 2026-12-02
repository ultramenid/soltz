// SPDX-License-Identifier: AGPL-3.0-only
//
// The languages the code editor colours, by the names CodeEditSourceEditor asks for (`CodeLanguage`,
// `TreeSitterLanguage`, `TreeSitterModel`). Its own languages package carries no licence, so this one is written here:
// the grammars and their highlight queries are TreeSitterLanguages' (MIT), fetched by scripts/fetch-grammars.sh.
import Foundation
@_exported import SwiftTreeSitter
import TreeSitterAstro
import TreeSitterBash
import TreeSitterBicep
import TreeSitterBlade
import TreeSitterC
import TreeSitterCMake
import TreeSitterCPP
import TreeSitterCSS
import TreeSitterCSharp
import TreeSitterDart
import TreeSitterDiff
import TreeSitterDockerfile
import TreeSitterElixir
import TreeSitterElm
import TreeSitterEmbeddedTemplate
import TreeSitterGlimmer
import TreeSitterGo
import TreeSitterGraphQL
import TreeSitterHCL
import TreeSitterHTML
import TreeSitterHaskell
import TreeSitterINI
import TreeSitterJSON
import TreeSitterJSON5
import TreeSitterJava
import TreeSitterJavaScript
import TreeSitterJulia
import TreeSitterKotlin
import TreeSitterLaTeX
import TreeSitterLiquid
import TreeSitterLua
import TreeSitterMake
import TreeSitterMarkdown
import TreeSitterNix
import TreeSitterOCaml
import TreeSitterObjectiveC
import TreeSitterPHP
import TreeSitterPHPOnly
import TreeSitterPascal
import TreeSitterPerl
import TreeSitterPrisma
import TreeSitterProto
import TreeSitterPug
import TreeSitterPython
import TreeSitterR
import TreeSitterRuby
import TreeSitterRust
import TreeSitterSCSS
import TreeSitterSQL
import TreeSitterSass
import TreeSitterScala
import TreeSitterSvelte
import TreeSitterSwift
import TreeSitterTOML
import TreeSitterTSX
import TreeSitterTwig
import TreeSitterTypeScript
import TreeSitterVue
import TreeSitterXML
import TreeSitterYAML
import TreeSitterZig

/// A language the editor knows, by the name an injection names it (`TreeSitterLanguage(rawValue:)`).
public enum TreeSitterLanguage: String, CaseIterable, Hashable, Sendable {
    case astro, bash, bicep, blade, c, cmake, cpp, csharp, css, dart, diff, dockerfile, ejs, elixir, elm, erb, glimmer, go,
         graphql, haskell, hcl, html, ini, java, javascript, json, json5, jsx, julia, kotlin, latex, liquid, lua, make,
         markdown, nix, objc, ocaml, pascal, perl, php, prisma, proto, pug, python, r, ruby, rust, sass, scala, scss, sql,
         svelte, swift, toml, tsx, twig, typescript, vue, xml, yaml, zig, plainText
    /// PHP with no `<?php` round it: what Blade's `{{ }}` and `@php` hold. No file is in it.
    case phponly
    /// Named by JavaScript's query for documentation comments; there is no grammar of it here.
    case jsdoc
}

/// A language as the editor takes it: its grammar, its comments and the files that are in it.
public struct CodeLanguage: Hashable, @unchecked Sendable {
    public let id: TreeSitterLanguage
    /// Endings (`swift`) and whole names (`Dockerfile` has none here, `Gemfile` does) of its files.
    public let extensions: Set<String>
    public let lineCommentString: String
    public let rangeCommentStrings: (String, String)
    /// What the editor reads besides highlights: `injections` where another language is written inside this one
    /// (`Injections/`), each part of it coloured as that language.
    public var additionalHighlights: Set<String>? { injections == nil ? nil : ["injections"] }

    init(_ id: TreeSitterLanguage, _ extensions: Set<String>, line: String = "", range: (String, String) = ("", "")) {
        self.id = id
        self.extensions = extensions
        lineCommentString = line
        rangeCommentStrings = range
    }

    public static func == (a: CodeLanguage, b: CodeLanguage) -> Bool { a.id == b.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Its name as the editor's bar shows it, Zed's.
    public var name: String {
        switch id {
        case .bash: "Shell Script"
        case .cpp: "C++"
        case .csharp: "C#"
        case .glimmer: "Handlebars"
        case .phponly: "PHP"
        case .jsdoc: "JSDoc"
        case .objc: "Objective-C"
        case .plainText: "Plain Text"
        default: Self.names[id] ?? id.rawValue
        }
    }

    private static let names: [TreeSitterLanguage: String] = [
        .astro: "Astro", .bicep: "Bicep", .blade: "Blade", .dockerfile: "Dockerfile", .graphql: "GraphQL", .ini: "INI",
        .kotlin: "Kotlin", .make: "Make", .vue: "Vue.js", .zig: "Zig", .c: "C", .cmake: "CMake", .css: "CSS", .dart: "Dart", .diff: "Diff",
        .elixir: "Elixir", .elm: "Elm", .go: "Go", .haskell: "Haskell", .hcl: "HCL", .html: "HTML", .java: "Java",
        .javascript: "JavaScript", .json: "JSON", .json5: "JSON5", .jsx: "JSX", .julia: "Julia", .latex: "LaTeX",
        .lua: "Lua", .markdown: "Markdown", .nix: "Nix", .ocaml: "OCaml", .pascal: "Pascal", .perl: "Perl", .php: "PHP",
        .proto: "Proto", .python: "Python", .r: "R", .ruby: "Ruby", .rust: "Rust", .scala: "Scala", .scss: "SCSS",
        .sql: "SQL", .svelte: "Svelte", .swift: "Swift", .toml: "TOML", .tsx: "TSX", .typescript: "TypeScript",
        .xml: "XML", .yaml: "YAML", .ejs: "EJS", .erb: "ERB", .liquid: "Liquid", .prisma: "Prisma", .pug: "Pug",
        .sass: "Sass", .twig: "Twig",
    ]

    /// Its tree-sitter grammar; none for plain text.
    public var language: Language? {
        let grammar: OpaquePointer? = switch id {
        case .astro: tree_sitter_astro()
        case .bash: tree_sitter_bash()
        case .bicep: tree_sitter_bicep()
        case .blade: tree_sitter_blade()
        case .c: tree_sitter_c()
        case .cmake: tree_sitter_cmake()
        case .cpp: tree_sitter_cpp()
        case .csharp: tree_sitter_c_sharp()
        case .css: tree_sitter_css()
        case .dart: tree_sitter_dart()
        case .diff: tree_sitter_diff()
        case .dockerfile: tree_sitter_dockerfile()
        case .elixir: tree_sitter_elixir()
        case .ejs, .erb: tree_sitter_embedded_template()
        case .elm: tree_sitter_elm()
        case .glimmer: tree_sitter_glimmer()
        case .go: tree_sitter_go()
        case .graphql: tree_sitter_graphql()
        case .haskell: tree_sitter_haskell()
        case .hcl: tree_sitter_hcl()
        case .html: tree_sitter_html()
        case .ini: tree_sitter_ini()
        case .java: tree_sitter_java()
        case .javascript, .jsx: tree_sitter_javascript()
        case .json: tree_sitter_json()
        case .json5: tree_sitter_json5()
        case .julia: tree_sitter_julia()
        case .kotlin: tree_sitter_kotlin()
        case .latex: tree_sitter_latex()
        case .liquid: tree_sitter_liquid()
        case .lua: tree_sitter_lua()
        case .make: tree_sitter_make()
        case .markdown: tree_sitter_markdown()
        case .nix: tree_sitter_nix()
        case .objc: tree_sitter_objc()
        case .ocaml: tree_sitter_ocaml()
        case .pascal: tree_sitter_pascal()
        case .perl: tree_sitter_perl()
        case .php: tree_sitter_php()
        case .phponly: tree_sitter_php_only()
        case .prisma: tree_sitter_prisma()
        case .pug: tree_sitter_pug()
        case .proto: tree_sitter_proto()
        case .python: tree_sitter_python()
        case .r: tree_sitter_r()
        case .ruby: tree_sitter_ruby()
        case .rust: tree_sitter_rust()
        case .sass: tree_sitter_sass()
        case .scala: tree_sitter_scala()
        case .scss: tree_sitter_scss()
        case .sql: tree_sitter_sql()
        case .svelte: tree_sitter_svelte()
        case .swift: tree_sitter_swift()
        case .toml: tree_sitter_toml()
        case .tsx: tree_sitter_tsx()
        case .twig: tree_sitter_twig()
        case .typescript: tree_sitter_typescript()
        case .vue: tree_sitter_vue()
        case .xml: tree_sitter_xml()
        case .yaml: tree_sitter_yaml()
        case .zig: tree_sitter_zig()
        case .plainText, .jsdoc: nil
        }
        return grammar.map(Language.init(language:))
    }

    /// Its highlight queries, a language it builds on first (TypeScript's are JavaScript's and its own).
    var highlights: [URL] {
        func query(_ folder: String, _ name: String = "highlights") -> URL? {
            Bundle.module.url(forResource: name, withExtension: "scm", subdirectory: "Queries/\(folder)")
        }
        let urls: [URL?] = switch id {
        case .cpp: [query("C"), query("CPP")]
        case .jsx: [query("JavaScript"), query("JavaScript", "highlights-jsx")]
        case .tsx: [query("JavaScript"), query("JavaScript", "highlights-jsx"), query("TSX")]
        case .typescript: [query("JavaScript"), query("TypeScript")]
        case .plainText, .jsdoc: []
        default: [query(Self.folder[id] ?? "")]
        }
        return urls.compactMap { $0 }
    }

    /// Where another language is written inside this one: a page's script and style, a template's code, a fence's
    /// language. JavaScript's family shares one.
    var injections: URL? {
        let name = switch id {
        case .jsx, .tsx, .typescript: "javascript"
        default: id.rawValue
        }
        return Bundle.module.url(forResource: name, withExtension: "scm", subdirectory: "Injections")
    }

    /// The folder of each language's queries, by TreeSitterLanguages' names.
    private static let folder: [TreeSitterLanguage: String] = [
        .astro: "Astro", .bash: "Bash", .bicep: "Bicep", .blade: "Blade", .dockerfile: "Dockerfile", .graphql: "GraphQL",
        .ini: "INI", .kotlin: "Kotlin", .make: "Make", .vue: "Vue", .zig: "Zig", .c: "C", .cmake: "CMake", .csharp: "CSharp", .css: "CSS",
        .dart: "Dart", .diff: "Diff", .elixir: "Elixir", .elm: "Elm", .glimmer: "Glimmer", .go: "Go", .haskell: "Haskell",
        .hcl: "HCL", .html: "HTML", .java: "Java", .javascript: "JavaScript", .json: "JSON", .json5: "JSON5",
        .julia: "Julia", .latex: "LaTeX", .lua: "Lua", .markdown: "Markdown", .nix: "Nix", .objc: "ObjectiveC",
        .ocaml: "OCaml", .pascal: "Pascal", .perl: "Perl", .php: "PHP", .proto: "Proto", .python: "Python", .r: "R",
        .ruby: "Ruby", .rust: "Rust", .scala: "Scala", .scss: "SCSS", .sql: "SQL", .svelte: "Svelte", .swift: "Swift",
        .toml: "TOML", .xml: "XML", .yaml: "YAML", .ejs: "EmbeddedTemplate", .erb: "EmbeddedTemplate", .liquid: "Liquid",
        .phponly: "PHPOnly", .prisma: "Prisma", .pug: "Pug", .sass: "Sass", .twig: "Twig",
    ]

    public static let astro = CodeLanguage(.astro, ["astro"], range: ("<!--", "-->"))
    public static let bash = CodeLanguage(.bash, [
        "sh", "bash", "zsh", "ksh", "bashrc", "zshrc", "zshenv", "zlogin", "zlogout", "profile", "bash_profile", "bash_aliases",
        "bash_logout", "zprofile", "envrc", "env", "command", "PKGBUILD", "APKBUILD",
        // Shell-like files with no grammar here, for their `#` comments and strings.
        "gitignore", "dockerignore", "npmignore", "gitattributes", "Procfile",
    ], line: "#")
    public static let bicep = CodeLanguage(.bicep, ["bicep", "bicepparam"], line: "//", range: ("/*", "*/"))
    /// Laravel's templates: its markup and directives, and the PHP in `{{ }}` and `@php` (`phponly`).
    public static let blade = CodeLanguage(.blade, ["blade.php"], range: ("{{--", "--}}"))
    public static let c = CodeLanguage(.c, ["c", "h"], line: "//", range: ("/*", "*/"))
    public static let cmake = CodeLanguage(.cmake, ["cmake", "CMakeLists.txt"], line: "#", range: ("#[[", "]]"))
    public static let cpp = CodeLanguage(.cpp, ["cc", "cpp", "cxx", "c++", "hh", "hpp", "hxx", "h++", "ino"], line: "//", range: ("/*", "*/"))
    public static let csharp = CodeLanguage(.csharp, ["cs", "csx"], line: "//", range: ("/*", "*/"))
    public static let css = CodeLanguage(.css, ["css", "pcss", "postcss"], range: ("/*", "*/"))
    public static let dart = CodeLanguage(.dart, ["dart"], line: "//", range: ("/*", "*/"))
    public static let diff = CodeLanguage(.diff, ["diff", "patch"])
    public static let dockerfile = CodeLanguage(.dockerfile, ["Dockerfile", "Containerfile", "dockerfile", "containerfile"], line: "#")
    public static let ejs = CodeLanguage(.ejs, ["ejs"], range: ("<%#", "%>"))
    public static let erb = CodeLanguage(.erb, ["erb", "rhtml"], range: ("<%#", "%>"))
    public static let elixir = CodeLanguage(.elixir, ["ex", "exs", "heex"], line: "#")
    public static let elm = CodeLanguage(.elm, ["elm"], line: "--", range: ("{-", "-}"))
    public static let glimmer = CodeLanguage(.glimmer, ["hbs", "handlebars"], range: ("{{!--", "--}}"))
    public static let go = CodeLanguage(.go, ["go"], line: "//", range: ("/*", "*/"))
    public static let graphql = CodeLanguage(.graphql, ["graphql", "graphqls", "gql"], line: "#")
    public static let haskell = CodeLanguage(.haskell, ["hs"], line: "--", range: ("{-", "-}"))
    public static let hcl = CodeLanguage(.hcl, ["hcl", "tf", "tfvars", "nomad"], line: "#", range: ("/*", "*/"))
    public static let html = CodeLanguage(.html, ["html", "htm", "xhtml", "shtml"], range: ("<!--", "-->"))
    public static let ini = CodeLanguage(.ini, [
        "ini", "cfg", "editorconfig", "gitconfig", "gitmodules", "npmrc", "desktop", "service", "timer", "pylintrc",
    ], line: "#")
    public static let java = CodeLanguage(.java, ["java"], line: "//", range: ("/*", "*/"))
    public static let javascript = CodeLanguage(.javascript, ["js", "mjs", "cjs"], line: "//", range: ("/*", "*/"))
    public static let json = CodeLanguage(.json, [
        "json", "jsonc", "jsonl", "ndjson", "geojson", "webmanifest", "babelrc", "eslintrc", "prettierrc", "swcrc", "ipynb",
        "code-workspace", "composer.lock", "flake.lock", "Pipfile.lock",
    ])
    public static let json5 = CodeLanguage(.json5, ["json5"], line: "//", range: ("/*", "*/"))
    public static let jsx = CodeLanguage(.jsx, ["jsx"], line: "//", range: ("/*", "*/"))
    public static let julia = CodeLanguage(.julia, ["jl"], line: "#", range: ("#=", "=#"))
    public static let kotlin = CodeLanguage(.kotlin, ["kt", "kts"], line: "//", range: ("/*", "*/"))
    public static let latex = CodeLanguage(.latex, ["tex", "ltx", "sty", "cls"], line: "%")
    public static let liquid = CodeLanguage(.liquid, ["liquid"], range: ("{% comment %}", "{% endcomment %}"))
    public static let lua = CodeLanguage(.lua, ["lua"], line: "--", range: ("--[[", "]]"))
    public static let make = CodeLanguage(.make, ["Makefile", "makefile", "GNUmakefile", "mk", "mak"], line: "#")
    public static let markdown = CodeLanguage(.markdown, ["md", "markdown", "mdx"], range: ("<!--", "-->"))
    public static let nix = CodeLanguage(.nix, ["nix"], line: "#", range: ("/*", "*/"))
    public static let objc = CodeLanguage(.objc, ["m", "mm"], line: "//", range: ("/*", "*/"))
    public static let ocaml = CodeLanguage(.ocaml, ["ml", "mli"], range: ("(*", "*)"))
    public static let pascal = CodeLanguage(.pascal, ["pas", "dpr", "lpr"], line: "//", range: ("{", "}"))
    public static let perl = CodeLanguage(.perl, ["pl", "pm"], line: "#")
    public static let php = CodeLanguage(.php, ["php", "phtml", "php3", "php4", "php5", "phps"], line: "//", range: ("/*", "*/"))
    public static let phponly = CodeLanguage(.phponly, [], line: "//", range: ("/*", "*/"))
    public static let prisma = CodeLanguage(.prisma, ["prisma"], line: "//")
    public static let proto = CodeLanguage(.proto, ["proto"], line: "//", range: ("/*", "*/"))
    public static let pug = CodeLanguage(.pug, ["pug", "jade"], line: "//-")
    public static let python = CodeLanguage(.python, ["py", "pyw", "pyi", "gyp", "bzl", "bazel", "star", "BUILD", "WORKSPACE", "Tiltfile"], line: "#")
    public static let r = CodeLanguage(.r, ["r", "rprofile"], line: "#")
    public static let ruby = CodeLanguage(.ruby, [
        "rb", "rake", "gemspec", "ru", "Gemfile", "Rakefile", "Podfile", "Fastfile", "Vagrantfile", "Brewfile", "Guardfile",
        "Dangerfile", "Capfile",
    ], line: "#")
    public static let rust = CodeLanguage(.rust, ["rs"], line: "//", range: ("/*", "*/"))
    public static let sass = CodeLanguage(.sass, ["sass"], line: "//", range: ("/*", "*/"))
    public static let scala = CodeLanguage(.scala, ["scala", "sc", "sbt"], line: "//", range: ("/*", "*/"))
    /// SCSS, and Less, whose syntax is near enough to it and which has no grammar worth taking.
    public static let scss = CodeLanguage(.scss, ["scss", "less"], line: "//", range: ("/*", "*/"))
    public static let sql = CodeLanguage(.sql, ["sql"], line: "--", range: ("/*", "*/"))
    public static let svelte = CodeLanguage(.svelte, ["svelte"], range: ("<!--", "-->"))
    public static let swift = CodeLanguage(.swift, ["swift"], line: "//", range: ("/*", "*/"))
    public static let toml = CodeLanguage(.toml, ["toml", "Cargo.lock", "Pipfile", "poetry.lock", "uv.lock"], line: "#")
    public static let tsx = CodeLanguage(.tsx, ["tsx"], line: "//", range: ("/*", "*/"))
    /// Twig, and Jinja and Nunjucks, whose `{{ }}` and `{% %}` are its own.
    public static let twig = CodeLanguage(.twig, ["twig", "jinja", "jinja2", "j2", "njk", "nunjucks"], range: ("{#", "#}"))
    public static let typescript = CodeLanguage(.typescript, ["ts", "mts", "cts"], line: "//", range: ("/*", "*/"))
    public static let vue = CodeLanguage(.vue, ["vue"], range: ("<!--", "-->"))
    public static let xml = CodeLanguage(.xml, ["xml", "plist", "svg", "xsd", "xsl", "xslt", "csproj", "storyboard", "xib"], range: ("<!--", "-->"))
    public static let yaml = CodeLanguage(.yaml, ["yaml", "yml"], line: "#")
    public static let zig = CodeLanguage(.zig, ["zig", "zon"], line: "//")
    public static let plainText = CodeLanguage(.plainText, [])

    public static let allLanguages: [CodeLanguage] = [
        .astro, .bash, .bicep, .blade, .c, .cmake, .cpp, .csharp, .css, .dart, .diff, .dockerfile, .elixir, .elm, .glimmer,
        .go, .graphql, .haskell, .hcl, .html, .ini, .java, .javascript, .json, .json5, .jsx, .julia, .kotlin, .latex, .lua,
        .make, .markdown, .nix, .objc, .ocaml, .pascal, .perl, .php, .proto, .python, .r, .ruby, .rust, .scala, .scss, .sql,
        .svelte, .swift, .toml, .tsx, .typescript, .vue, .xml, .yaml, .zig, .ejs, .erb, .liquid, .phponly, .prisma, .pug,
        .sass, .twig,
    ]

    /// The language a fence or a template names (`typescript`, `ts`, `shell`): by its name, else as the ending of a
    /// file. Nil for one not here.
    public static func named(_ name: String) -> CodeLanguage? {
        let lower = name.lowercased()
        if let id = TreeSitterLanguage(rawValue: lower), let found = allLanguages.first(where: { $0.id == id }) { return found }
        let aliases = ["shell": "sh", "console": "sh", "shellsession": "sh", "golang": "go", "objective-c": "m", "c#": "cs",
                       "javascriptreact": "jsx", "typescriptreact": "tsx", "dotenv": "env", "jinja": "j2"]
        let found = detect(fileName: "x." + (aliases[lower] ?? lower))
        return found == .plainText ? nil : found
    }

    /// The language of a file by its name: a whole name the language lists (`Gemfile`), else one that only goes on
    /// after such a name (`Dockerfile.dev`, `.env.local`), else its ending of two parts (`x.blade.php`), else of one,
    /// else a dotfile's name (`.zshrc`), else plain text.
    public static func detect(fileName name: String) -> CodeLanguage {
        if let byName = allLanguages.first(where: { $0.extensions.contains(name) }) { return byName }
        if ["Dockerfile.", "Containerfile."].contains(where: name.hasPrefix) { return .dockerfile }
        if name.hasPrefix(".env.") { return .bash }
        let parts = name.lowercased().split(separator: ".")
        if parts.count > 2, let both = allLanguages.first(where: { $0.extensions.contains(parts.suffix(2).joined(separator: ".")) }) {
            return both
        }
        let ending = (name as NSString).pathExtension.lowercased()
        let dotfile = name.hasPrefix(".") ? String(name.dropFirst()).lowercased() : ""
        return allLanguages.first { !ending.isEmpty && $0.extensions.contains(ending) || !dotfile.isEmpty && $0.extensions.contains(dotfile) }
            ?? .plainText
    }
}

/// The highlight query of each language, made once (`TreeSitterModel.shared.query(for:)`).
public final class TreeSitterModel: @unchecked Sendable {
    public static let shared = TreeSitterModel()
    private let lock = NSLock()
    private var made: [TreeSitterLanguage: SwiftTreeSitter.Query?] = [:]

    /// Nil for plain text, or for queries this grammar cannot read.
    public func query(for id: TreeSitterLanguage) -> SwiftTreeSitter.Query? {
        lock.lock()
        defer { lock.unlock() }
        if let query = made[id] { return query }
        guard let language = CodeLanguage.allLanguages.first(where: { $0.id == id }), let grammar = language.language else {
            made[id] = .some(nil)
            return nil
        }
        func query(_ urls: [URL]) -> SwiftTreeSitter.Query? {
            let text = urls.compactMap { try? Data(contentsOf: $0) }.reduce(Data()) { $0 + $1 + Data("\n".utf8) }
            return try? SwiftTreeSitter.Query(language: grammar, data: text)
        }
        // Its injections go in the same query, as the editor reads them; ones this grammar cannot read cost only them.
        let found = query(language.highlights + [language.injections].compactMap { $0 }) ?? query(language.highlights)
        made[id] = found
        return found
    }
}

extension CodeLanguage {
    /// What the highlight query names in `text`, each by its range in UTF-16 and the query's name for it
    /// (`keyword.function`), for text that is in no editor: a diff's two sides, a code block of a preview. A range
    /// inside another comes after it, so colouring them in order leaves the inner one's colour on top.
    public func captures(in text: String) -> [(range: NSRange, name: String)] {
        guard let grammar = language, let query = TreeSitterModel.shared.query(for: id) else { return [] }
        let parser = Parser()
        guard (try? parser.setLanguage(grammar)) != nil, let tree = parser.parse(text) else { return [] }
        var seen: Set<NSRange> = []
        return query.execute(in: tree).resolve(with: .init(string: text))
            .flatMap(\.captures)
            .compactMap { capture in
                // What a query names only to find something (`_name`) or to hand to another language is no colour.
                capture.name.flatMap { $0.hasPrefix("_") || $0.hasPrefix("injection.") ? nil : seen.insert(capture.range).inserted ? (capture.range, $0) : nil }
            }
            .sorted { $0.range.location != $1.range.location ? $0.range.location < $1.range.location : $0.range.length > $1.range.length }
    }
}
