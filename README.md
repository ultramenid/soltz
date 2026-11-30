<p align="center"><img src="docs/icon.png" width="128" height="128" alt="The Soltz app icon"></p>

# Soltz

A native macOS SSH client: terminals and file transfer, nothing else. Free, no account. macOS 27 or later, Apple
silicon.

![Soltz in dark mode: the sidebar of hosts with one host's tabs under it, and three of its terminals side by side in a tab, two of them with an agent at work](docs/screenshot-dark.png)

![The same window in light mode](docs/screenshot-light.png)

Soltz is a Swift rewrite of [Voltius](https://github.com/VoltiusApp/voltius): its Rust core is a trimmed, modified
copy of that project's backend, and the app is a port of its frontend. Licensed under the GNU Affero General Public
License v3.0 (`LICENSE`); credits and third-party notices are in `NOTICE.md`.

## Sessions that stay

A terminal on a host runs inside tmux on that host (GNU screen where there is no tmux), one session a pane. So it
outlives the connection, and the app:

- **A dropped connection** reconnects by itself, to the same shell.
- **Quit and open Soltz again**, and every tab and pane is back where it was: a terminal attached to the session it
  was, a files pane on its folder. A shell on this Mac that had an agent in it (Claude Code, Codex, Gemini and
  others) starts that agent again where it left off; Claude Code and Antigravity come back to the very conversation
  each pane had.
- **From another Mac.** A session running on a host that is not open on this Mac is listed under the host, dimmed,
  while you are connected to that host: one another Mac has open, or one left running. Click it to open it here,
  scrollback and all. The host itself is asked what it has; nothing is synced and there is no account. Both Macs
  need the host saved, with the same user on it. The Mac you type on has the session at its own window's size.
- **Closing a terminal ends its session** on the host, wherever else it is open. Quitting the app ends none.

A host with neither tmux nor screen connects all the same; its sessions end with the connection.

## The window

A sidebar of hosts, the panes of the tab on screen, and under them one strip of tabs, every host's together.

- **Sidebar.** Groups hold hosts, and a host holds its open tabs: one row a tab, and a tab of several panes shows
  its icon as a stack. Click a host to show its tab and to open or close its folder; double-click one that has no
  tab to connect. Double-click a session, or choose Rename from its menu, to give it a name of your own; an empty
  name gives it back its shell's. To hide the sidebar, click the button beside the window's title, press ⌘B, or
  sweep two fingers to the left in the left half of the window; the same button, ⌘B, or a sweep to the right
  brings it back.
- **Panes.** A tab holds one pane or several, of one host or of several. Drag a host or a session from the sidebar
  onto a pane to open a new pane on that side of it, or onto the strip for a new tab. Drag a pane by its header to
  put it beside another, to swap the two, or onto the strip to make it a tab of its own. Its header also maximizes
  it, or floats it in a small card over the corner of the window. A new pane or tab opens in the folder of the one
  it was opened from.
- **Files.** "+" asks whether the new tab is the host's terminal or its files. A files pane is the host; this Mac's
  side is Finder: drop files in to upload them, download, or open a file to edit it and save it back.

| Keys | |
| --- | --- |
| ⌘T | New tab on the host shown |
| ⇧⌘+ | New session: terminal or files |
| ⇧⌘O | New host |
| ⌘D, ⇧⌘D | Split right, split down |
| ⇧⌘ and an arrow | New pane on that side |
| ⇧⌘Return | Maximize the pane, or restore it |
| ⌃Tab, ⌃⇧Tab | Next tab, previous tab |
| ⌘W, ⇧⌘W | Close the pane, close the tab |
| ⌘B | Hide or show the sidebar |
| ⌘, | Settings |

## Agents

An agent running in a pane (Claude Code, Antigravity and others, on this Mac or on a host) shows as a mark on the
pane, its tab and its sidebar row: at work, waiting, or asking for you.

Soltz notifies you when one finishes or asks for you, unless you are already at that pane. Click the notification
to go to it. The Dock icon counts the panes waiting for you until you come to them.

### Agents using your hosts

An agent on your Mac (Claude Code, or anything that speaks the Model Context Protocol) can run commands on the hosts
you have open. It is off until you turn on **Settings › Agents › Use Connected Hosts**. Then give the agent the
command the button under it copies, as a stdio MCP server:

```sh
claude mcp add soltz -- nc -U "$HOME/Library/Application Support/Soltz/mcp.sock"
```

It gets two tools: `list_hosts`, the hosts connected now, and `run_command`, a command on one of them over the
connection Soltz already has, with its output and exit status. A host without a tab open is out of its reach.

## Install

1. Download `Soltz-<version>.zip` from [Releases](https://github.com/ultramenid/soltz/releases/latest), unzip it and
   move Soltz to Applications.
2. Open it. macOS refuses the first time, because the build is not notarized by Apple (see "What you trust"): open
   System Settings → Privacy & Security, find the line about Soltz and click Open Anyway. This is asked once.

To update, download the newer release and replace the app; your hosts and saved logins stay. The Keychain then asks
once to let the new build use Soltz's vault key (choose Always Allow), for the same reason.

## Build

Needs Rust (through rustup, which reads `core/rust-toolchain.toml`) and Apple's Command Line Tools. Full Xcode is
optional; with it the app gets its layered icon.

```sh
sh scripts/bundle-app.sh        # builds the core if needed, then build/Soltz.app
open build/Soltz.app
```

The build is signed ad hoc, so macOS asks before the first launch, and the Keychain asks for access to the vault key
once after every rebuild.

## Tests

```sh
sh scripts/test-all.sh                              # every Swift package
(cd core/crates/soltz-core && cargo test)           # Rust core
SOLTZ_HARNESS=1 sh scripts/bundle-app.sh            # build/test.noindex/SoltzTest.app, the app with its test harness
build/test.noindex/SoltzTest.app/Contents/MacOS/Soltz --smoke    # the app on temp data and an in-memory keychain
sh scripts/e2e.sh                                   # the app against a throwaway sshd on 127.0.0.1
```

The tests never read or write your real data, your login keychain or `~/.ssh`, and connect to no host but
127.0.0.1. The unit tests inside upstream's Rust modules (`#[cfg(test)]` blocks under `core/`) are not run here:
they need fixtures that are not in this repository.

## Security

How Soltz treats what you give it:

- **Host keys.** The first time you connect to a host, Soltz shows its key fingerprint and waits; nothing is sent
  until you trust it. A key that later changes is shown beside the trusted one, and accepting it replaces the old
  one. Cancel is the default answer to both.
- **Saved passwords and keys** are encrypted in `secrets.enc` (XChaCha20-Poly1305); its key is in the macOS
  Keychain. A host's environment-variable values, notes and pre/post commands are in the vault too. What is left in
  plain files in `~/Library/Application Support/Soltz` (readable only by you) is what names a host: its name,
  address, port, user, group and options.
- **A host that logs in with a key never gets your password**, and a jump host gets only its own login.
- **Servers are not trusted.** A server cannot open channels towards your Mac that Soltz did not ask for. File
  names a server lists are checked before they become paths on your Mac,
  downloaded files are marked as downloaded (macOS checks apps and scripts among them before their first run), and
  a program in the terminal must ask before it can change your clipboard. Risky pastes are asked about.
- **Sessions.** The names of the sessions a host lists are checked before one goes into a command, as file names
  are. What a launch reopens is kept in `workspace.json` beside the hosts: which host, which session and which
  folder, and no login.
- **Agents.** Off unless you turn it on. An agent reaches only hosts you are connected to, over a socket in Soltz's
  folder that only your user can open: no network port, so nothing on a web page or another machine can reach it.
  It cannot connect to a host, answer a host-key question or read a saved login. While it is on, any program
  running as you can use it the same way.
- **Updates.** The app only checks whether a newer release exists and links to its page on GitHub. It downloads and
  installs nothing.

### What you trust

- The **terminal engine** is [Ghostty](https://github.com/ghostty-org/ghostty), taken as a prebuilt library from
  [libghostty-spm](https://github.com/Lakr233/libghostty-spm), a third-party package that builds Ghostty with its
  own patches. That library runs inside the app, so it sees your keystrokes and the terminal's output. It is pinned
  twice: to one commit of the package (`Packages/SoltzTerminal/Package.swift`), and to the SHA-256 of the library
  itself (`scripts/bundle-app.sh`, which refuses to build with any other). The pins make sure you get the same
  binary every time; they do not make it reviewed: it is not built from source or audited here. To change that,
  build it with the package's own `build.sh` from Ghostty's source and update the hash.
- The **SSH implementation** is [russh](https://github.com/Eugeny/russh), with the versions in
  `core/crates/soltz-core/Cargo.lock` (builds use exactly those: `--locked`).
- Builds are **not signed with an Apple Developer ID** and not notarized.

### Reporting a problem

Please report security problems privately, as a
[security advisory](https://github.com/ultramenid/soltz/security/advisories/new), rather than in a public issue.
Anything else is welcome as an [issue](https://github.com/ultramenid/soltz/issues).
