<p align="center">
  <img src="Assets.xcassets/AppIcon.appiconset/icon_1024x1024.png" width="128" height="128" alt="Nusto logo">
</p>

<h1 align="center">Nusto</h1>

<p align="center">
  A native macOS terminal for developers who live inside Claude Code and Codex CLI.
</p>

<p align="center">
  <a href="https://nusto.top/"><strong>nusto.top</strong></a>
  ·
  <a href="README.zh-CN.md">中文</a>
  ·
  <a href="https://github.com/yangjike-ai/nusto">GitHub</a>
  ·
  <a href="https://nusto.top/">Download</a>
  ·
  <a href="#build-from-source">Build</a>
  ·
  <a href="#implementation-status">Status</a>
</p>

<p align="center">
  <a href="https://nusto.top/"><img alt="Website" src="https://img.shields.io/badge/website-nusto.top-38bdf8"></a>
  <img alt="Platform" src="https://img.shields.io/badge/platform-macOS-0f172a">
  <img alt="Language" src="https://img.shields.io/badge/language-Swift-f97316">
  <img alt="License" src="https://img.shields.io/badge/license-AGPL--3.0--or--later-22c55e">
  <img alt="Status" src="https://img.shields.io/badge/status-active%20development-38bdf8">
</p>

<p align="center">
  <img src="imgs/hero.png" alt="Nusto in action — Memory Atlas, Context Inventory, and Quota Bar over a native macOS terminal" width="900">
</p>

---

## See your AI agent's internal state

Nusto is a macOS-only, open-source terminal multiplexer built for AI coding workflows. Native [Ghostty](https://ghostty.org/)-powered rendering on the surface — and underneath, a calm HUD layer for the parts of agent work that are usually invisible: memory, context, subscription usage, and remote session state.

> **Other terminals stop at the shell. Nusto goes deeper.**

When you live inside Claude Code or Codex CLI, the questions that matter aren't *"what is the shell doing?"* They are: which memories are loaded, how much context is left, am I about to hit a quota, can I check on the agent from another device. Nusto turns those questions into first-class UI instead of side-channel guesswork.

→ Visit **[nusto.top](https://nusto.top/)** for screenshots, the full feature tour, and the latest release.

## Features

### Memory Atlas — *Memory, made visible.*

Nusto scans your Claude memory files and renders them as a force-directed graph. Open it with `⌘⇧M`, inspect any node, pin what matters, and insert references mid-prompt with `⌘⇧I` — without leaving the terminal. Scoped per project.

### Context & Quota — *Every token, accounted for.*

A pane-level **Context Inventory** drawer shows token totals, category breakdowns, cache hints, history, and read-only eviction suggestions (`⌘⇧C` to toggle). The **Quota Bar** in the title bar tracks Claude and Codex usage with reset times you can trust.

### Remote Control — *Your agent, in your pocket.*

Pair an iPhone by QR code. Watch your AI terminal — what it's doing right now, what memories it has, how much context is left. Send safe input back: text, enter, escape, scoped to AI panes. Mac-side approval for every binding.

### Built right — *Powered by Ghostty. Designed to disappear.*

Real macOS terminal underneath: native rendering, native input, native speed. Tokyo Night base, cyber-cyan accents, subtle scan-line texture, focus dimming. The UI gets out of your way.

## Install

**Recommended** — download the latest `.dmg` from **[nusto.top](https://nusto.top/)**.

**Requirements:** macOS 13 or later · Intel & Apple Silicon

On first launch, Nusto may offer to install a small Claude statusline helper if it detects `~/.claude/` but no usage tracker. The prompt is one-shot, and either choice is safe.

## Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| New workspace | `⌘N` |
| New split | `⌘D` |
| Close pane | `⌘W` |
| Switch workspaces | `⌘1` – `⌘9` |
| New window | `⌘⇧N` |
| Toggle Context Inventory | `⌘⇧C` |
| Open Memory Atlas | `⌘⇧M` |
| Insert memory reference | `⌘⇧I` |
| Open command palette | `⌘K` |
| Toggle sidebar pin | `⌘B` |
| Remote status / pairing | Title-bar antenna button · Settings → Remote |
| Quota setup / details | Title-bar usage strip · gear button |

## Build from source

### Requirements

- macOS 13 or later
- Xcode 15 or later
- `xcodegen`, only if you want to regenerate `nusto.xcodeproj` from `project.yml`

`GhosttyKit.xcframework` is included in this repository, so a Zig toolchain is **not** required for a normal local build. To rebuild the framework from the Ghostty submodule, see [docs/ghostty-fork.md](docs/ghostty-fork.md).

```sh
git clone https://github.com/yangjike-ai/nusto.git
cd nusto
open nusto.xcodeproj
```

In Xcode:

1. Select the `nusto` scheme and the `My Mac` destination.
2. For both `nusto` and `nustoTests`, set Signing & Capabilities to local signing.
3. Press `⌘R` to run the app.
4. Press `⌘U` to run the test suite.

A smoke-test checklist for manual verification lives at [docs/smoke-test.md](docs/smoke-test.md).

## Implementation status

> Nusto v1 is in active development. The app builds and launches, and the main product surfaces are present, but some lower-level integrations intentionally ship as MVP implementations while the terminal bridge evolves.

| Area | Status |
| --- | --- |
| Window chrome, background opacity, blur, settings, multi-window support | Working |
| Workspace and pane tree, persistence, shortcuts, terminal survival across switches | Working |
| Quota Bar for Claude and Codex, first-launch installer, searchable settings | Working |
| Remote Mac registration, QR pairing, AI-only session publishing, text/enter/escape input | Working MVP |
| Memory Atlas overlay, project sidebar, detail panel, save-as-memory flow | Working |
| Searchable settings (General, Appearance, Terminal, Shortcuts, Memory Atlas, Quota, Remote, About) | Working |
| `GhosttyTerminalView` | Working MVP — search, IME composition, image transfer, drag and drop, copy mode, scrollbar UI deferred |
| Foreground process detection | Process-wide (1 Hz sysctl scan); per-pane attribution deferred until Ghostty exposes a per-surface PTY fd |
| Token counting | Heuristic estimator; real tokenizer / FFI path deferred |
| Embeddings | Deterministic hashing vectorizer; local semantic embeddings deferred |
| Inline `@memory` trigger | Manual `⌘⇧I` works; auto-popup awaits a reliable terminal buffer-read API |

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
docs/          Documentation, smoke tests, design specs, plans
imgs/          README hero media (PNG / GIF)
```

## Roadmap

- Replace heuristic token counting with a stronger tokenizer path.
- Replace hashing vectors with local semantic embeddings.
- Reliable inline `@memory` triggering once terminal buffer readback is available.
- Improve per-pane process attribution when Ghostty exposes the needed PTY handle.
- Harden Remote Control beyond the current text / enter / escape input surface.
- Expand export and import flows for Memory Atlas and Context Inventory snapshots.

## Contributing

This project is early and moving quickly. Useful contributions: bug reports, focused repros, screenshots of broken layouts, build notes for new macOS / Xcode versions, and small patches that keep the product direction intact — **native terminal first, agent state visible, visual noise low.**

Before opening a larger change, start with an issue or design note so the scope stays clear.

## License

Nusto is licensed under **AGPL-3.0-or-later**. See source file headers for details.

This repository includes a Ghostty submodule under its own MIT license; see [ghostty/LICENSE](ghostty/LICENSE). The prebuilt `GhosttyKit.xcframework` is built from that submodule.
