#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-only
# Builds Ghostty's terminal-state library, libghostty-vt, from source for Packages/SoltzVT:
# GhosttyVt.xcframework there (the static library and its C headers). It is the half of a terminal that keeps the
# screen: parser, grid, scrollback, key and mouse encoding, and what to draw of a frame. Nothing in it draws:
# Packages/SoltzRender does, and gets from the same source the font a terminal has when none is named.
# Needs zig (`brew install zig`), in the version Ghostty builds with. Rerun, it builds only if what is there was
# built from another commit; remove GhosttyVt.xcframework to have it built again regardless.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
# The source is pinned by commit, which names its content. Zig fetches what Ghostty depends on by the hashes in its
# build.zig.zon.
ghostty_commit=56de3f0f6786a3ff4f971d075a28f73409212983
zig_version=0.17.1
src="$root/build/ghostty-src"
pkg="$root/Packages/SoltzVT"
xcframework="$pkg/GhosttyVt.xcframework"
fonts="$root/Packages/SoltzRender/Sources/SoltzRender/Fonts"

if [ "$(cat "$xcframework/ghostty-commit" 2>/dev/null)" = "$ghostty_commit" ] && [ -f "$fonts/OFL.txt" ]; then
  exit 0
fi

if [ "$(zig version 2>/dev/null)" != "$zig_version" ]; then
  echo "error: zig $zig_version is needed (brew install zig); found '$(zig version 2>/dev/null)'" >&2
  exit 1
fi

mkdir -p "$src"
cd "$src"
[ -d .git ] || { git init -q . && git remote add origin https://github.com/ghostty-org/ghostty.git; }
if [ "$(git rev-parse -q --verify HEAD 2>/dev/null)" != "$ghostty_commit" ]; then
  git fetch -q --depth 1 origin "$ghostty_commit"
  git checkout -q --detach FETCH_HEAD
fi
if [ "$(git rev-parse HEAD)" != "$ghostty_commit" ] || [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  echo "error: $src is not Ghostty at $ghostty_commit, unchanged; not building" >&2
  exit 1
fi
zig build -Demit-lib-vt -Doptimize=ReleaseFast

# shortcut: a hand-written single-slice XCFramework (no xcodebuild with Command Line Tools), arm64 macOS only, as
# scripts/build-core.sh makes its own; `zig build -Demit-lib-vt -Demit-xcframework=true` once Xcode is around.
staged="$(mktemp -d)"
trap 'rm -rf "$staged"' EXIT
slice="$staged/GhosttyVt.xcframework/macos-arm64"
mkdir -p "$slice/Headers"
cp zig-out/lib/libghostty-vt.a "$slice/"
cp -R zig-out/include/ghostty "$slice/Headers/"
# The module map Ghostty's own build gives this library (src/build/GhosttyLibVt.zig).
cat >"$slice/Headers/module.modulemap" <<'MAP'
module GhosttyVt {
    umbrella header "ghostty/vt.h"
    export *
}
MAP
cat >"$staged/GhosttyVt.xcframework/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>AvailableLibraries</key>
	<array>
		<dict>
			<key>BinaryPath</key>
			<string>libghostty-vt.a</string>
			<key>HeadersPath</key>
			<string>Headers</string>
			<key>LibraryIdentifier</key>
			<string>macos-arm64</string>
			<key>LibraryPath</key>
			<string>libghostty-vt.a</string>
			<key>SupportedArchitectures</key>
			<array>
				<string>arm64</string>
			</array>
			<key>SupportedPlatform</key>
			<string>macos</string>
		</dict>
	</array>
	<key>CFBundlePackageType</key>
	<string>XFWK</string>
	<key>XCFrameworkFormatVersion</key>
	<string>1.0</string>
</dict>
</plist>
PLIST

# What it was built from, for the check above.
echo "$ghostty_commit" >"$staged/GhosttyVt.xcframework/ghostty-commit"
rm -rf "$xcframework"
mv "$staged/GhosttyVt.xcframework" "$xcframework"
# JetBrains Mono, the font Ghostty has built in, with its licence (OFL 1.1).
rm -rf "$fonts"
mkdir -p "$fonts"
cp src/font/res/JetBrainsMonoNerdFont-*.ttf src/font/res/OFL.txt "$fonts/"
echo "SoltzVT: libghostty-vt $(du -h "$xcframework/macos-arm64/libghostty-vt.a" | cut -f1) from Ghostty ${ghostty_commit:0:12}, in $xcframework"
