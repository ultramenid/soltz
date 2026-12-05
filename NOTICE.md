# Notices

Soltz is free software under the GNU Affero General Public License v3.0 (see `LICENSE`).

## Upstream

Soltz's Rust core (`core/crates/soltz-core`, `core/crates/soltz-crypto`) is a modified version of the backend of
Voltius (https://github.com/VoltiusApp/voltius), Copyright © 2026 Killian Pavy, used and distributed under the GNU
Affero General Public License v3.0. The Swift app is a port of that project's frontend. Changes made in 2026: the
desktop/mobile shell and web frontend were removed, the core was put behind a UniFFI API, features other than the
terminal and file transfer were removed, and the project was renamed. Source files without a licence header under
`core/` are upstream's, under the same licence.

## Third-party software built into the app

- **Ghostty** (its terminal-state library, `libghostty-vt`), Copyright © Mitchell Hashimoto and Ghostty
  contributors, MIT License. https://github.com/ghostty-org/ghostty. Built into that library: **simdutf**
  (Apache-2.0 / MIT), **Highway** (Apache-2.0 / BSD-3-Clause) and **Wuffs** (Apache-2.0), each under its own licence.
- **JetBrains Mono**, with Nerd Fonts' symbols (the terminal's built-in font), Copyright 2020 The JetBrains Mono
  Project Authors, SIL Open Font License 1.1; the licence is beside the font in the app.
  https://github.com/JetBrains/JetBrainsMono, https://github.com/ryanoasis/nerd-fonts
- **Rust crates** listed in `core/crates/soltz-core/Cargo.lock`, among them russh and russh-sftp (Apache-2.0),
  tokio (MIT), rustls (Apache-2.0 / ISC / MIT), ring (Apache-2.0 and ISC), the RustCrypto crates (Apache-2.0 / MIT)
  and uniffi (MPL-2.0), each under the licence named in its own package.

The MIT License, under which the MIT-licensed parts above are used:

> Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
> documentation files (the "Software"), to deal in the Software without restriction, including without limitation
> the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and
> to permit persons to whom the Software is furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all copies or substantial portions of
> the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO
> THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
> AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF
> CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
> IN THE SOFTWARE.

## The code editor

The editor pane is built on these, each under its own licence; the licences travel with the app in
`Contents/Resources/Licenses`.

- **CodeEditSourceEditor** and **CodeEditTextView**, Copyright © 2022–2023 CodeEdit, MIT License.
  https://github.com/CodeEditApp. Soltz carries a copy of each (`Packages/CodeEditSourceEditor`,
  `Packages/CodeEditTextView`), changed in 2026: no SwiftLint plugin, no CodeEditSymbols, SwiftUI's `@State` written
  as its property wrapper and previews removed (Command Line Tools have neither macro), its languages from
  `SoltzLanguages` instead of CodeEditLanguages, an injected language found by `CodeLanguage.named` and its query's predicates resolved, its scroll view clipping its gutter (`TextViewController.loadView`), a capture name with a dot coloured as what is before it, Markdown's capture names coloured, the theme's colour of a capture public, a clear background drawn as none, a wrapped line's rows after the first typeset to their break and not past it (`Typesetter.layoutTextUntilLineBreak`), text drawn without font smoothing, as the terminal's is, a line's view placed with no Auto Layout constraints (`LineFragmentView.init`), a hidden minimap laying out no lines (`MinimapContentView.layout`), a line's view keeping the picture of its line until the line changes (`LineFragmentView.updateLayer`; the minimap's draws itself), and text coloured a screen ahead of what is seen, in blocks of 8192 characters (`VisibleRangeProvider.ahead`), and the text drawn on one GPU canvas (`TextView+Canvas.swift`: `TextCanvasView`; the layout manager making no line views, `drawsLineViews`; responsive scrolling off and the clip view followed in the same pass), the canvas kept when a new text storage empties the text view (`TextView+SetText.swift`), and the gutter's numbers on a canvas of their own, each number's line made once (`GutterView+Canvas.swift`), the canvas covering 300 points beyond what is in sight above and below and placed again only when what is in sight comes within 150 points of its edge, the gutter's covering as far as the text's (`TextView.canvasMargin`, `canvasCovers`), a layout pass that only laid lines out asking the canvas to draw only where they are (`TextLayoutManager.layoutLines`), the fold ribbon drawn as chevrons and a hairline with no timer (`LineFoldRibbonView+Draw.swift`, its cap shapes removed), a fold's brackets not emphasised, a fold's placeholder painted on the canvas (`TextAttachment.paint`, `LineFoldPlaceholder.paint`) the gutter's numbers coloured per appearance, several cursors typing what is typed without the one cursor's filters (`shouldApplyMutation`), an edit at several cursors one step to undo (`replaceCharacters(in:with:)`), a selection after a replacement moved by the length put in less the length taken out (`didReplaceCharacters`), selections that meet merged (`mergeSelections`), ⌥-click adding or taking away a cursor (`TextView+Mouse.swift`), and cut, copy and paste at several cursors as VS Code has them, the line when nothing is selected (`TextView+CopyPaste.swift`), for which both packages require macOS 27 and depend on SoltzCanvas; the line views remain for the minimap and where `TextCanvas.isOn` is turned off (tests).
- **TreeSitterLanguages**, Copyright © 2021 Simon Støvring, MIT License. https://github.com/simonbs/TreeSitterLanguages.
  Its grammars and highlight queries, fetched at one commit by `scripts/fetch-grammars.sh`, are each their authors',
  under MIT or Apache-2.0, some queries from nvim-treesitter (Apache-2.0); its `LANGUAGE_SOURCES.md` and `Licenses`
  say whose, and come with the app.
- **Grammars of their own repositories**, each fetched at one commit and checksum by `scripts/fetch-grammars.sh`: Kotlin
  (fwcd/tree-sitter-kotlin), Zig, Make and Vue (tree-sitter-grammars), Dockerfile (camdencheek/tree-sitter-dockerfile),
  GraphQL (bkegley/tree-sitter-graphql), Blade (EmranMR/tree-sitter-blade), PHP without its tags
  (tree-sitter/tree-sitter-php), EJS and ERB (tree-sitter/tree-sitter-embedded-template), Twig (gbprod/tree-sitter-twig),
  Pug (zealot128/tree-sitter-pug), Liquid (hankthetank27/tree-sitter-liquid), Prisma (victorhqc/tree-sitter-prisma) and
  Sass (bajrangCoder/tree-sitter-sass), MIT License; INI (justinmk/tree-sitter-ini), Apache License 2.0. Their licences and commits are in
  `Packages/SoltzLanguages/Licenses/Outside`.
- **SwiftTreeSitter**, **TextFormation**, **TextStory** and **Rearrange**, Copyright © Chime, BSD 3-Clause License.
- **tree-sitter**, Copyright © 2018–2024 Max Brunsfeld, MIT License.
- **Swift Collections**, Copyright © Apple Inc. and the Swift project authors, Apache License 2.0.

