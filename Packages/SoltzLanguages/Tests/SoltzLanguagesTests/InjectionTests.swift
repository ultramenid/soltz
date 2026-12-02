// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import SoltzLanguages

/// What another language is written inside a file, as the editor finds it: its query's `injection.content` and the
/// language named, found by `CodeLanguage.named`.
private func injected(_ file: String, _ text: String) -> Set<TreeSitterLanguage> {
    let language = CodeLanguage.detect(fileName: file)
    let parser = Parser()
    guard let grammar = language.language, (try? parser.setLanguage(grammar)) != nil, let tree = parser.parse(text),
          let query = TreeSitterModel.shared.query(for: language.id) else { return [] }
    let context = Predicate.Context(string: text)
    return Set(query.execute(in: tree).resolve(with: context).compactMap { $0.injection(with: context.textProvider) }
        .compactMap { CodeLanguage.named($0.name)?.id })
}

@Suite struct InjectionTests {
    /// A language's injections are in its query: a node name its grammar lacks would cost it all its colours.
    @Test func everyInjectionCompiles() throws {
        for language in CodeLanguage.allLanguages where language.injections != nil {
            let grammar = try #require(language.language)
            let text = (language.highlights + [language.injections!]).compactMap { try? Data(contentsOf: $0) }
                .reduce(Data()) { $0 + $1 + Data("\n".utf8) }
            #expect((try? Query(language: grammar, data: text)) != nil, "\(language.id)'s highlights and injections")
            #expect(language.additionalHighlights == ["injections"])
        }
    }

    @Test func webPages() {
        #expect(injected("a.html", #"<div onclick="go()"><script>const a = 1</script><style>.a{}</style><script type="application/json">{}</script></div>"#)
                == [.javascript, .css, .json])
        #expect(injected("a.vue", #"<template><div :a="x" @click="go">{{ x }}</div></template><script setup lang="ts">const a: number = 1</script><style scoped lang="scss">.a{}</style>"#)
                == [.javascript, .typescript, .scss])
        #expect(injected("a.svelte", #"<script lang="ts">let a = 1</script><p on:click={go}>{a}</p><style>.a{}</style>"#)
                == [.typescript, .javascript, .css])
        #expect(injected("a.astro", "---\nconst a = 1\n---\n<p>{a}</p><script>let b</script><style>.a{}</style>") == [.typescript, .css])
        #expect(injected("x.blade.php", "<p>{{ $a }}</p>@if($a) x @endif <script>let b</script>") == [.phponly, .javascript])
        #expect(injected("a.php", "<div><?php echo $a; ?></div>") == [.html])
        #expect(injected("a.md", "# hi\n\n```ts\nconst a = 1\n```\n\n```shell\nls\n```\n") == [.typescript, .bash])
        #expect(injected("a.js", "const s = css`a { b: c }`; const h = html`<p></p>`") == [.css, .html])
        #expect(injected("a.ts", "const s = css`a { b: c }`") == [.css])
        #expect(injected("a.ejs", "<p><%= user.name %></p>") == [.html, .javascript])
        #expect(injected("a.html.erb", "<p><%= @user.name %></p>") == [.html, .ruby])
        #expect(injected("a.twig", "<p>{{ name }}</p>") == [.html])
        #expect(injected("a.liquid", "<p>{{ name }}</p>") == [.html])
    }

    /// The new languages' files, and those coloured as a near one.
    @Test func webFiles() {
        let cases: [(String, TreeSitterLanguage)] = [
            ("index.twig", .twig), ("base.html.j2", .twig), ("page.njk", .twig), ("a.ejs", .ejs), ("show.html.erb", .erb),
            ("theme.liquid", .liquid), ("schema.prisma", .prisma), ("index.pug", .pug), ("a.sass", .sass), ("a.less", .scss),
            ("a.pcss", .css), ("a.d.ts", .typescript), ("tsconfig.json", .json), ("welcome.blade.php", .blade),
        ]
        for (file, id) in cases { #expect(CodeLanguage.detect(fileName: file).id == id, "\(file)") }
        #expect(CodeLanguage.named("ts")?.id == .typescript)
        #expect(CodeLanguage.named("shell")?.id == .bash)
        #expect(CodeLanguage.named("nonsense") == nil)
    }
}
