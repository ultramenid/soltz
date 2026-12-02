// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// A file's icon in the editor's tree, by its kind as Zed's icon theme tells them, drawn with the system's symbols:
/// a whole name first (`package.json`, `Dockerfile`), then its ending, then a dotfile's name.
enum FileIcon {
    static func symbol(for name: String, folder: Bool, open: Bool) -> String {
        if folder { return folders[name.lowercased()] ?? (open ? "folder.fill" : "folder") }
        let lower = name.lowercased()
        if let symbol = names[lower] { return symbol }
        if lower.hasPrefix("readme") { return "info.circle" }
        if lower.hasPrefix("license") || lower.hasPrefix("licence") || lower.hasPrefix("copying") { return "checkmark.seal" }
        if lower.hasPrefix("dockerfile") || lower.hasSuffix(".dockerfile") { return "shippingbox" }
        if lower.hasPrefix(".env") { return "key" }
        if lower.hasSuffix(".blade.php") { return "chevron.left.forwardslash.chevron.right" }
        let ending = (lower as NSString).pathExtension
        if let symbol = endings[ending] { return symbol }
        return "doc"
    }

    /// Folders whose name says what is in them.
    private static let folders: [String: String] = [
        "config": "folder.badge.gearshape", ".config": "folder.badge.gearshape", "settings": "folder.badge.gearshape",
        ".github": "folder.badge.gearshape", ".vscode": "folder.badge.gearshape", ".zed": "folder.badge.gearshape",
        "node_modules": "shippingbox", "vendor": "shippingbox", "packages": "shippingbox", "pods": "shippingbox",
        "test": "testtube.2", "tests": "testtube.2", "spec": "testtube.2", "__tests__": "testtube.2",
        "database": "cylinder", "db": "cylinder", "migrations": "cylinder",
        "public": "globe", "www": "globe", "static": "globe",
        "assets": "photo.on.rectangle", "images": "photo.on.rectangle", "img": "photo.on.rectangle", "icons": "photo.on.rectangle",
        "docs": "book", "doc": "book",
        "scripts": "terminal", "bin": "terminal",
        "routes": "arrow.triangle.turn.up.right.diamond",
        "build": "hammer", "dist": "hammer", "target": "hammer", "out": "hammer",
    ]

    /// Whole file names.
    private static let names: [String: String] = [
        "package.json": "shippingbox", "package-lock.json": "lock", "composer.json": "shippingbox", "composer.lock": "lock",
        "cargo.toml": "shippingbox", "cargo.lock": "lock", "gemfile": "shippingbox", "gemfile.lock": "lock",
        "yarn.lock": "lock", "pnpm-lock.yaml": "lock", "bun.lockb": "lock", "poetry.lock": "lock", "go.sum": "lock",
        "go.mod": "shippingbox", "package.swift": "swift", "podfile": "shippingbox", "podfile.lock": "lock",
        "requirements.txt": "shippingbox", "pyproject.toml": "shippingbox", "pipfile": "shippingbox", "pipfile.lock": "lock",
        "makefile": "hammer", "gnumakefile": "hammer", "cmakelists.txt": "hammer", "justfile": "hammer", "rakefile": "hammer",
        "build.gradle": "hammer", "pom.xml": "hammer",
        ".gitignore": "arrow.triangle.branch", ".gitattributes": "arrow.triangle.branch", ".gitmodules": "arrow.triangle.branch",
        ".gitkeep": "arrow.triangle.branch",
        ".editorconfig": "gearshape", ".prettierrc": "gearshape", ".eslintrc": "gearshape", ".npmrc": "gearshape",
        ".nvmrc": "gearshape", ".dockerignore": "shippingbox", "docker-compose.yml": "shippingbox", "docker-compose.yaml": "shippingbox",
        "compose.yml": "shippingbox", "compose.yaml": "shippingbox",
        "artisan": "terminal", ".zshrc": "terminal", ".bashrc": "terminal", ".profile": "terminal",
        "changelog.md": "clock", "changelog": "clock",
    ]

    /// File endings.
    private static let endings: [String: String] = [
        "swift": "swift",
        "json": "curlybraces", "jsonc": "curlybraces", "json5": "curlybraces",
        "js": "j.square", "mjs": "j.square", "cjs": "j.square", "jsx": "atom",
        "ts": "t.square", "mts": "t.square", "cts": "t.square", "tsx": "atom",
        "html": "chevron.left.forwardslash.chevron.right", "htm": "chevron.left.forwardslash.chevron.right",
        "xml": "chevron.left.forwardslash.chevron.right", "vue": "chevron.left.forwardslash.chevron.right",
        "svelte": "chevron.left.forwardslash.chevron.right", "astro": "chevron.left.forwardslash.chevron.right",
        "plist": "chevron.left.forwardslash.chevron.right",
        "css": "paintbrush", "scss": "paintbrush", "sass": "paintbrush", "less": "paintbrush",
        "md": "doc.richtext", "mdx": "doc.richtext", "markdown": "doc.richtext", "rst": "doc.richtext",
        "txt": "doc.plaintext", "log": "list.bullet.rectangle",
        "sh": "terminal", "bash": "terminal", "zsh": "terminal", "fish": "terminal", "ps1": "terminal", "bat": "terminal",
        "yml": "gearshape", "yaml": "gearshape", "toml": "gearshape", "ini": "gearshape", "conf": "gearshape",
        "cfg": "gearshape", "properties": "gearshape", "env": "key",
        "lock": "lock", "pem": "key", "key": "key", "crt": "key", "pub": "key",
        "sql": "cylinder", "sqlite": "cylinder", "db": "cylinder", "prisma": "cylinder",
        "csv": "tablecells", "tsv": "tablecells", "xlsx": "tablecells",
        "png": "photo", "jpg": "photo", "jpeg": "photo", "gif": "photo", "webp": "photo", "heic": "photo", "ico": "photo",
        "bmp": "photo", "tiff": "photo", "svg": "photo",
        "mp4": "film", "mov": "film", "webm": "film", "mkv": "film",
        "mp3": "music.note", "wav": "music.note", "m4a": "music.note", "flac": "music.note", "ogg": "music.note",
        "ttf": "textformat", "otf": "textformat", "woff": "textformat", "woff2": "textformat",
        "zip": "doc.zipper", "gz": "doc.zipper", "tgz": "doc.zipper", "tar": "doc.zipper", "xz": "doc.zipper",
        "bz2": "doc.zipper", "7z": "doc.zipper", "rar": "doc.zipper",
        "pdf": "doc.richtext.fill",
        "diff": "plusminus", "patch": "plusminus",
        "test": "testtube.2",
        "php": "p.square", "py": "p.square", "pyi": "p.square",
        "rb": "r.square", "rs": "r.square", "r": "r.square",
        "go": "g.square", "java": "j.square", "kt": "k.square", "kts": "k.square", "c": "c.square", "h": "h.square",
        "cpp": "c.square", "cc": "c.square", "hpp": "h.square", "cs": "c.square", "m": "m.square", "mm": "m.square",
        "dart": "d.square", "lua": "l.square", "ex": "e.square", "exs": "e.square", "erl": "e.square",
        "hs": "h.square", "scala": "s.square", "zig": "z.square", "nix": "n.square", "pl": "p.square",
        "tf": "t.square", "hcl": "h.square", "graphql": "g.square", "gql": "g.square", "proto": "p.square",
        "jl": "j.square", "ml": "o.square", "elm": "e.square", "clj": "c.square",
    ]
}
