// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import SoltzLanguages
import Testing

struct SoltzLanguagesTests {
    /// Every language's grammar loads and its highlight queries compile against it: a grammar of another tree-sitter
    /// ABI, or a query naming a node its grammar lacks, fails here and not as an uncoloured file.
    @Test(arguments: CodeLanguage.allLanguages)
    func grammarAndQueries(_ language: CodeLanguage) {
        #expect(!language.name.isEmpty && language.name != language.id.rawValue)
        #expect(language.language != nil)
        #expect(TreeSitterModel.shared.query(for: language.id) != nil)
    }

    /// A query colours what it should: Swift's `let` is a keyword, its string a string.
    @Test func swiftIsColoured() throws {
        let language = try #require(CodeLanguage.swift.language)
        let query = try #require(TreeSitterModel.shared.query(for: .swift))
        let parser = Parser()
        try parser.setLanguage(language)
        let tree = try #require(parser.parse("let greeting = \"hello\""))
        let names = Set(query.execute(in: tree).flatMap { $0.captures.compactMap(\.name) })
        #expect(names.contains { $0.hasPrefix("keyword") })
        #expect(names.contains { $0.hasPrefix("string") })
    }

    /// Text in no editor is coloured by the same queries: each name with its range, an inner one after its outer.
    @Test func captures() {
        let text = "let greeting = \"hi \\(name)\""
        let found = CodeLanguage.swift.captures(in: text)
        let words: [String] = found.map { found in String(found.name.prefix { $0 != "." }) + " " + (text as NSString).substring(with: found.range) }
        let places = found.map { $0.range.location }
        #expect(words.contains("keyword let"))
        #expect(words.contains { $0.hasPrefix("string ") })
        #expect(places == places.sorted())
        #expect(CodeLanguage.plainText.captures(in: text).isEmpty)
    }

    @Test func detection() {
        #expect(CodeLanguage.detect(fileName: "main.swift") == .swift)
        #expect(CodeLanguage.detect(fileName: "App.TSX") == .tsx)
        #expect(CodeLanguage.detect(fileName: "Gemfile") == .ruby)
        #expect(CodeLanguage.detect(fileName: ".zshrc") == .bash)
        #expect(CodeLanguage.detect(fileName: "notes.txt") == .plainText)
        #expect(CodeLanguage.detect(fileName: "Makefile") == .make)
        #expect(CodeLanguage.detect(fileName: "Dockerfile") == .dockerfile)
        #expect(CodeLanguage.detect(fileName: "Dockerfile.dev") == .dockerfile)
        #expect(CodeLanguage.detect(fileName: ".env") == .bash)
        #expect(CodeLanguage.detect(fileName: ".env.example") == .bash)
        #expect(CodeLanguage.detect(fileName: ".gitignore") == .bash)
        #expect(CodeLanguage.detect(fileName: "CMakeLists.txt") == .cmake)
        #expect(CodeLanguage.detect(fileName: "welcome.blade.php") == .blade)
        #expect(CodeLanguage.detect(fileName: "composer.lock") == .json)
        #expect(CodeLanguage.detect(fileName: "package-lock.json") == .json)
        #expect(CodeLanguage.detect(fileName: "Program.cs") == .csharp)
        #expect(CodeLanguage.detect(fileName: "AppDelegate.m") == .objc)
        #expect(CodeLanguage.detect(fileName: "analysis.R") == .r)
        #expect(CodeLanguage.detect(fileName: "build.sbt") == .scala)
        #expect(CodeLanguage.detect(fileName: "App.svelte") == .svelte)
        #expect(CodeLanguage.detect(fileName: "flake.nix") == .nix)
        #expect(CodeLanguage.detect(fileName: "BUILD") == .python)
        #expect(CodeLanguage.detect(fileName: "index.php") == .php)
        #expect(CodeLanguage.detect(fileName: "build.gradle.kts") == .kotlin)
        #expect(CodeLanguage.detect(fileName: "App.vue") == .vue)
        #expect(CodeLanguage.detect(fileName: "build.zig.zon") == .zig)
        #expect(CodeLanguage.detect(fileName: "schema.graphql") == .graphql)
        #expect(CodeLanguage.detect(fileName: "setup.cfg") == .ini)
        #expect(CodeLanguage.detect(fileName: "rules.mk") == .make)
        #expect(CodeLanguage.detect(fileName: ".editorconfig") == .ini)
        #expect(CodeLanguage.cpp.name == "C++" && CodeLanguage.bash.name == "Shell Script" && CodeLanguage.plainText.name == "Plain Text")
    }

    /// Each language added with the second list colours something of its own, not only loads.
    @Test(arguments: [
        (CodeLanguage.csharp, "class A { int x = 1; }"), (.objc, "@interface A : NSObject\n@end"), (.haskell, "main = putStrLn \"hi\""),
        (.ocaml, "let x = \"hi\""), (.perl, "my $x = \"hi\";"), (.r, "x <- \"hi\""), (.julia, "function f() \"hi\" end"),
        (.scala, "val x = \"hi\""), (.nix, "{ x = \"hi\"; }"), (.proto, "syntax = \"proto3\";"), (.cmake, "set(X \"hi\")"),
        (.elm, "x = \"hi\""), (.latex, "\\section{Hi}"), (.pascal, "begin x := 'hi'; end."), (.bicep, "param x string = 'hi'"),
        (.json5, "{ x: 'hi' }"), (.svelte, "<p>{x}</p>"), (.astro, "<p>hi</p>"), (.glimmer, "<p>{{x}}</p>"),
        (.kotlin, "val x = \"hi\""), (.zig, "const x = \"hi\";"), (.dockerfile, "FROM alpine\nRUN echo hi"),
        (.make, "all: main.o\n\tcc -o all main.o"), (.graphql, "query { user(id: 1) { name } }"), (.ini, "[core]\nbare = false"),
        (.vue, "<template><p>{{ x }}</p></template>"), (.blade, "@if($x)<p>{{ $x }}</p>@endif"),
    ])
    func coloured(_ language: CodeLanguage, _ text: String) {
        #expect(TreeSitterModel.shared.query(for: language.id) != nil)
        #expect(!language.captures(in: text).isEmpty)
    }
}
