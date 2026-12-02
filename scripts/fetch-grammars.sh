#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-only
# The code editor's grammars and highlight queries (Packages/SoltzLanguages): TreeSitterLanguages (MIT; each grammar's
# own licence, MIT or Apache-2.0, in its Licenses folder) at one commit, checked, and of it only the languages below.
# Its package is not depended on: it brings Runestone, whose target `TreeSitter` SwiftPM will not have beside
# tree-sitter's own. bundle-app.sh runs this; so must whoever builds App or SoltzLanguages in a new clone.
set -eu
commit=0e7dc0e1791fdb3be615e1873f17446e7e0694dd
sha256=c893d3589aadff525343cb1d239a86a80aa386b1afe23116432e4febd96d31ae
# The same list as Packages/SoltzLanguages/Package.swift's `grammars`, with `outside`'s names.
languages="Astro Bash Bicep Blade C CMake CPP CSharp CSS SCSS Dart Diff Dockerfile Elixir Elm EmbeddedTemplate Glimmer Go GraphQL HCL HTML Haskell INI JSON JSON5 Java JavaScript Julia Kotlin LaTeX Liquid Lua Make Markdown Nix ObjectiveC OCaml PHP PHPOnly Pascal Perl Prisma Proto Pug Python R Ruby Rust SQL Sass Scala Svelte Swift TOML TSX Twig TypeScript Vue XML YAML Zig"
# Grammars that archive lacks, each from its own repository at one commit, checked the same way: name, repository,
# commit, sha256 of its codeload archive, then its highlight queries in order (a path in it, or @Name for the archive's
# language it builds on). A repository of several grammars names the one taken after a colon (`owner/repo:folder`).
# Only a generated parser is taken: the tree-sitter CLI is not run here.
outside="
Blade EmranMR/tree-sitter-blade b5291d1ba207a8ebb8383b2ecb8a8a6535210a50 284a752f7d8480515c18dff14912e51f52cd5f03f07922fd2cc838b3d92331ab @HTML queries/highlights.scm
EmbeddedTemplate tree-sitter/tree-sitter-embedded-template 3499d85f0a0d937c507a4a65368f2f63772786e1 c6ab115f321b5e6e3269d5efbf2fcfc2cc7bee50ceba9ca1f922a54c4f255491 queries/highlights.scm
Dockerfile camdencheek/tree-sitter-dockerfile 971acdd908568b4531b0ba28a445bf0bb720aba5 0263fd719ce93ea663847a49b501052c2b93853e33ffc5e8ddca3a739d7db246 queries/highlights.scm
GraphQL bkegley/tree-sitter-graphql 5e66e961eee421786bdda8495ed1db045e06b5fe ff542fddb51b1f1c110bb36fa16703d2212eeae0c0d12a2e1bf813c5f5db9507 queries/graphql/highlights.scm
INI justinmk/tree-sitter-ini e4018b5176132b4f3c5d6e61cea383f42288d0f5 f444e80e285393763a22931b192d4f883088c0f9c20561e8a77e2149bfc66bc9 queries/highlights.scm
Kotlin fwcd/tree-sitter-kotlin d6af96d2e23ef0a8ff5ab512864378cf08fba311 8be2036317c39784f3a93a62c79be76f21b9f5222deeb1a498896d2a75702939 queries/highlights.scm
Liquid hankthetank27/tree-sitter-liquid e45dbac8c5fa95b1f0e00e7e0c04bc8855823391 8e8176fdeb87291b5932d2ae509f2206fcac28703a0445bd11bbe2ac410595e1 queries/highlights.scm
Make tree-sitter-grammars/tree-sitter-make 70613f3d812cbabbd7f38d104d60a409c4008b43 bd60f6d2950086ba5d1d81e0890fc3e4e71e4d276b58b8cc1e1e95c9609ce331 queries/highlights.scm
PHPOnly tree-sitter/tree-sitter-php:php_only c1e13490bd656b8869cd47e6f74997ed46750a08 86ac20308ba775d977494b9546a74f991a1821f10946643efc820702bb2313d3 queries/highlights.scm
Prisma victorhqc/tree-sitter-prisma 3556b2c1f20ec9ac91e92d32c43d9d2a0ca3cc49 9f89b34dffa3fcceb981b298927b0676596579a42a6a4919f7c3cbe4cfe074a8 queries/highlights.scm
Pug zealot128/tree-sitter-pug 13e9195370172c86a8b88184cc358b23b677cc46 2d8543a22e48bfecdd713cd13c531321d7921273af0d5ec3773422002e29e682 queries/highlights.scm
Sass bajrangCoder/tree-sitter-sass fb280c41b070657e4ff4d4e5e6eea6cb19efd9b8 b6cd6538805e1543c327da54e25eeb3ef0b58cd728c8e48a342c2b416c42854b queries/highlights.scm
Twig gbprod/tree-sitter-twig 2208d2a3c3ee7ef378e97df2e51c18feb7ee9dfc 6315cf0a47d7246d65b0ad06350de741b4bcccc7c2c4cb3caf7705e8ad51b0d8 queries/highlights.scm
Vue tree-sitter-grammars/tree-sitter-vue ce8011a414fdf8091f4e4071752efc376f4afb08 e62913c5709ed1e68616bb85aedb2641a0c35c6b6709986ab71487d54b16ad0d queries/html_tags/highlights.scm queries/vue/highlights.scm
Zig tree-sitter-grammars/tree-sitter-zig 6479aa13f32f701c383083d8b28360ebd682fb7d 34b338658c7548ea7e723b9a74a18bba76d16bf453bc4a9deb13f2f507f4e725 queries/highlights.scm
"

root=$(cd "$(dirname "$0")/.." && pwd)
pkg="$root/Packages/SoltzLanguages"
stamp="$pkg/Grammars/.fetched"
want="$commit $languages $(echo $outside)"
[ "$(cat "$stamp" 2>/dev/null)" = "$want" ] && exit 0

mkdir -p "$root/build"
# fetch <owner/repo> <commit> <sha256>: its archive in build/, checked, its path printed.
fetch() {
  cache="$root/build/$(basename "$1")-$2.tar.gz"
  if [ ! -f "$cache" ]; then
    curl -sfL -o "$cache.partial" "https://codeload.github.com/$1/tar.gz/$2"
    mv "$cache.partial" "$cache"
  fi
  if ! echo "$3  $cache" | shasum -a 256 -c - >/dev/null 2>&1; then
    rm -f "$cache"
    echo "fetch-grammars: $1 $2 is not the archive pinned here" >&2
    exit 1
  fi
  echo "$cache"
}
cache=$(fetch simonbs/TreeSitterLanguages "$commit" "$sha256")

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tar xzf "$cache" -C "$tmp"
src="$tmp/TreeSitterLanguages-$commit"
queries="$pkg/Sources/SoltzLanguages/Queries"
rm -rf "$pkg/Grammars" "$queries" "$pkg/Licenses"
mkdir -p "$pkg/Grammars" "$queries"
for l in $languages; do
  [ -d "$src/Sources/TreeSitter$l" ] || continue # one of `outside`
  cp -R "$src/Sources/TreeSitter$l" "$pkg/Grammars/"
  mkdir -p "$queries/$l"
  cp "$src/Sources/TreeSitter${l}Queries/"*.scm "$queries/$l/"
done
cp -R "$src/Licenses" "$pkg/Licenses"
cp "$src/LICENSE" "$pkg/Licenses/TreeSitterLanguages-LICENSE.txt"
cp "$src/LANGUAGE_SOURCES.md" "$pkg/Licenses/"

mkdir -p "$pkg/Licenses/Outside"
echo "$outside" | while read -r name repo at sum highlights; do
  [ -n "$name" ] || continue
  folder=""
  case $repo in *:*) folder="/${repo#*:}" repo=${repo%%:*} ;; esac
  archive=$(fetch "$repo" "$at" "$sum")
  mkdir "$tmp/$name"
  tar xzf "$archive" -C "$tmp/$name"
  top=$(echo "$tmp/$name"/*)
  from="$top$folder"
  grammar="$pkg/Grammars/TreeSitter$name"
  mkdir -p "$grammar/src" "$grammar/include" "$queries/$name"
  cp -R "$from/src/parser.c" "$from/src/tree_sitter" "$grammar/src/"
  for extra in scanner.c tag.h; do [ ! -f "$from/src/$extra" ] || cp "$from/src/$extra" "$grammar/src/"; done
  # A scanner shared by a repository's grammars (tree-sitter-php's) is put beside the one that includes it.
  if grep -q '"../../common/scanner.h"' "$grammar/src/scanner.c" 2>/dev/null; then
    cp "$top/common/scanner.h" "$grammar/src/common-scanner.h"
    sed -i '' 's|"../../common/scanner.h"|"common-scanner.h"|' "$grammar/src/scanner.c"
  fi
  function=$(sed -nE 's/^(TS_PUBLIC |extern )?const TSLanguage \*(tree_sitter_[a-z0-9_]*)\(void\).*/\2/p' "$from/src/parser.c" | head -1)
  [ -n "$function" ] || { echo "fetch-grammars: no language function in $repo's parser" >&2; exit 1; }
  printf '#ifdef __cplusplus\nextern "C" {\n#endif\n\ntypedef struct TSLanguage TSLanguage;\nconst TSLanguage *%s(void);\n\n#ifdef __cplusplus\n}\n#endif\n' "$function" > "$grammar/include/public.h"
  # Neovim's own predicates mean nothing to SwiftTreeSitter, which lets every match through them: its Lua patterns
  # here are regular expressions as they are, and its spell captures are left out.
  for h in $highlights; do
    case $h in @*) cat "$queries/${h#@}/highlights.scm" ;; *) cat "$top/$h" ;; esac
    echo
  done | sed -E -e 's/#(not-)?lua-match\?/#\1match?/g' -e 's/[[:space:]]*@(no)?spell([^[:alnum:]_.]|$)/\2/g' > "$queries/$name/highlights.scm"
  cp "$top/LICENSE" "$pkg/Licenses/Outside/$name-LICENSE.txt"
  echo "$name: https://github.com/$repo/tree/$at" >> "$pkg/Licenses/Outside/SOURCES.txt"
done
echo "$want" > "$stamp"
echo "fetch-grammars: $(echo $languages | wc -w | tr -d ' ') languages, from TreeSitterLanguages ${commit%"${commit#????????}"} and $(echo "$outside" | grep -c .) repositories"
