<p align="center">
  <img src="Assets.xcassets/AppIcon.appiconset/icon_1024x1024.png" width="128" height="128" alt="Nusto logo">
</p>

<h1 align="center">Nusto</h1>

<p align="center">
  A native macOS terminal for developers who live inside Claude Code and Codex CLI.
</p>

<p align="center">
  <a href="README.zh-CN.md">Chinese</a>
  |
  <a href="#build-and-run">Build</a>
  |
  <a href="#implementation-status">Status</a>
  |
  <a href="docs/smoke-test.md">Smoke test</a>
</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/platform-macOS-0f172a">
  <img alt="Language" src="https://img.shields.io/badge/language-Swift-f97316">
  <img alt="License" src="https://img.shields.io/badge/license-AGPL--3.0--or--later-22c55e">
  <img alt="Status" src="https://img.shields.io/badge/status-active%20development-38bdf8">
</p>

---

## What is Nusto?

Nusto is a macOS-only, open-source terminal multiplexer built for AI coding workflows. It keeps the speed and rendering feel of a native Ghostty-powered terminal, then adds a calm HUD layer for the parts of agent work that are usually invisible: memory, context, subscription usage, and remote session state.

The product idea is simple: **see your AI agent's internal state without leaving the terminal.**

## Highlights

| Feature | What it does |
| --- | --- |
| Memory Atlas | Scans Claude memory files and renders them as a force-directed graph. Open it with `Cmd+Shift+M`, inspect nodes, pin important memories, and insert references with `Cmd+Shift+I`. |
| Context Inventory | Shows a pane-level context drawer with token totals, category breakdowns, cache hints, history, and read-only eviction suggestions. |
| Quota Bar | Adds a compact title-bar usage strip for Claude and Codex windows, with reset details and an explicit settings gear. |
| Remote Control | Lets a registered Mac pair with a phone by QR code, approve pairing requests, publish AI terminal snapshots, and route safe phone input back to AI panes. |
| Workspace sidebar | Provides vertical workspace tabs with hover expansion, pinning, renaming, focus state, per-AI subtitles, and multi-window support. |
| Native terminal core | Hosts a libghostty surface, spawns the user's shell, and forwards keyboard, mouse, focus, and resize events. |
| Calm visual system | Uses a Tokyo Night base, cyber-cyan accents, HUD corner brackets, scan-line texture, and restrained focus dimming. |

## Why another terminal?

Most terminals show process output. Nusto is aimed at a narrower job: running AI coding agents for long stretches and keeping the agent's working state visible.

When you are deep in Claude Code or Codex CLI, the important questions are often not "what is the shell doing?" They are "which memories are in play?", "how full is this context window?", "am I close to a usage limit?", and "can I check or nudge the agent from another device?" Nusto turns those questions into first-class UI instead of side-channel guesswork.

## Screens and controls

| Area | Shortcut or location |
| --- | --- |
| New workspace | `Cmd+N` |
| New split | `Cmd+D` |
| Close pane | `Cmd+W` |
| Switch workspaces | `Cmd+1` through `Cmd+9` |
| New window | `Cmd+Shift+N` |
| Toggle Context Inventory | `Cmd+Shift+C` |
| Open Memory Atlas | `Cmd+Shift+M` |
| Insert memory reference | `Cmd+Shift+I` |
| Open command palette | `Cmd+K` |
| Toggle sidebar pin | `Cmd+B` |
| Remote status and pairing | Title-bar antenna button, or Settings -> Remote |
| Quota setup and details | Title-bar usage strip or gear button |

## Implementation status

> Nusto v1 is in active development. The app builds and launches, and the main product surfaces are present, but some lower-level integrations intentionally ship as MVP implementations while the terminal bridge evolves.

| Area | Status |
| --- | --- |
| Window chrome, background opacity, blur, settings, and multi-window support | Working |
| Workspace and pane tree, persistence, shortcuts, and terminal survival across workspace switches | Working |
| Quota Bar for Claude and Codex, first-launch installer, title-bar gear, and searchable settings pane | Working |
| Remote Mac registration, QR pairing, approval UI, AI-only session publishing, visible text snapshots, and text/enter/escape input routing | Working MVP |
| Memory Atlas full overlay, project sidebar, detail panel, and save-as-memory flow | Working |
| Searchable settings | Working across eight panes: General, Appearance, Terminal, Shortcuts, Memory Atlas, Quota, Remote, and About. |
| GhosttyTerminalView | Working MVP: hosts libghostty, spawns `$SHELL`, and forwards core input and resize events. Search, IME composition, image transfer, drag and drop, keyboard copy mode, and scrollbar UI are deferred. |
| Foreground process detection | Working process-wide: a sysctl process-tree scan runs at 1 Hz. Per-pane attribution is deferred until Ghostty exposes a per-surface PTY fd. |
| Token counting | Heuristic estimator for now. A real tokenizer or FFI path is deferred. |
| Embeddings | Deterministic hashing vectorizer for now. Local semantic embeddings are deferred. |
| Inline `@memory` trigger | `Cmd+Shift+I` insertion works. Automatic popup after typing `@memory ` is scaffolded and waiting on a reliable terminal buffer-read API. |

## Build and run

### Requirements

- macOS 13 or later
- Xcode 15 or later
- `xcodegen`
- Zig, if you build `GhosttyKit.xcframework` from source

The public source tree does not commit the generated `GhosttyKit.xcframework`.
Build it from the Ghostty submodule before opening Xcode:

```sh
git clone <repository-url>
cd nusto
git submodule update --init --recursive
./scripts/setup.sh
xcodegen generate
open nusto.xcodeproj
```

In Xcode:

1. Select the `nusto` scheme and the `My Mac` destination.
2. For both `nusto` and `nustoTests`, set Signing & Capabilities to local signing.
3. Press `Cmd+R` to run the app.
4. Press `Cmd+U` to run the test suite.

On first launch, Nusto may offer to install a small Claude statusline helper if it detects `~/.claude/` but no usage tracker. The prompt is one-shot, and either choice is safe.

## Project layout

```text
Sources/
  App/         AppDelegate, AppModel, ContentView, NustoApp
  Window/      MainWindowController, background controller, background view
  Workspace/   Workspace state, controller, persistence
  Pane/        Pane model, split tree, pane tree view
  Terminal/    Ghostty app bridge, terminal surface, terminal pane
  Sidebar/     Sidebar controller, shell, AI subtitles, workspace tab rows
  Quota/       Claude and Codex parsers, poller, UI, installer
  Remote/      Remote protocol, registration, pairing, session publishing, phone input routing
  Context/     Inventory store, stream parser, tokenizer scaffold
  Drawer/      Bottom drawer shell, expanded inventory, history sparkline
  Atlas/       Memory scanner, parser, graph, layout, UI overlays
  Settings/    Settings model, persistence, appearance pane
  Aesthetic/   Palette, typography, focus dimming, scan-line primitives
Tests/         XCTest bundles by module
docs/
  ghostty-fork.md
  release-setup.md
  smoke-test.md
```

## Roadmap

- Replace heuristic token counting with a stronger tokenizer path.
- Replace hashing vectors with local semantic embeddings.
- Add reliable inline `@memory` triggering once terminal buffer readback is available.
- Improve per-pane process attribution when Ghostty exposes the needed PTY handle.
- Harden Remote Control beyond the current text, enter, and escape input surface.
- Expand export and import flows for Memory Atlas and Context Inventory snapshots.

## Contributing

This project is early and moving quickly. Useful contributions include bug reports, focused repros, screenshots of broken layouts, build notes for new macOS and Xcode versions, and small patches that keep the product direction intact: native terminal first, agent state visible, visual noise low.

Before opening a larger change, start with an issue or design note so the scope stays clear. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Releases

Signed and notarized public builds are distributed through GitHub Releases.
Nusto still uses `nusto-remote` to decide update policy; GitHub only hosts the downloadable assets. Maintainer release setup is documented in [docs/release-setup.md](docs/release-setup.md).

## License

Nusto is licensed under AGPL-3.0-or-later. See [LICENSE](LICENSE).

This repository includes a Ghostty submodule under its own license. See [ghostty/LICENSE](ghostty/LICENSE) after initializing submodules. Release artifacts may include `GhosttyKit.xcframework`, built from that submodule.
