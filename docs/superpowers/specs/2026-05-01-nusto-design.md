---
date: 2026-05-01
status: draft (pending user review)
audience: future implementers, writing-plans agent
---

# nusto · Design Spec

## Summary

nusto is a macOS-only, open-source terminal multiplexer for users running Claude Code CLI and Codex CLI. It reuses cmux's Ghostty rendering bridge (GhosttyKit / libghostty submodule) but rewrites the application layer from scratch. The product narrative is **"see your AI agent's internal state"** — three hero features render normally invisible aspects (memory, context, subscription usage) into a single restrained sci-fi command surface.

The visual language is Tokyo Night base with cyber-cyan accent, JetBrains Mono / SF Mono throughout, HUD corner brackets, scan-line micro-textures, and letterform monospace tags instead of emoji icons. Calm UI principle: only the focused element and items needing attention carry color; everything else recedes.

---

## 1. Project Context

### 1.1 What it is

A native macOS terminal app with vertical workspace tabs (Zen-browser-style hover-expand sidebar), 4-pane layouts inside each workspace, and three hero features that visualize Claude/Codex internal state.

### 1.2 Audience

Open source. Target audience is developers who run Claude Code CLI and/or Codex CLI for AI coding work. Distribution goal is viral on GitHub / Twitter — every screenshot should be self-promoting.

### 1.3 Positioning vs cmux

cmux already exists as a macOS terminal for AI coding agents using libghostty. nusto:
- **Reuses**: ghostty submodule + GhosttyKit bridge + workspace/pane infrastructure patterns
- **Replaces**: visual identity, hero features, sidebar UX, settings model
- **Skips**: cmux's notification rings, in-app browser as primary mode (still supported as a pane type but not a flagship), Claude Code Teams orchestration UI

nusto is **not a cmux fork** — it is a separate Swift project that shares the libghostty integration layer.

### 1.4 Platform & tech stack

- macOS only (no Linux/Windows in v1; not planned for v1.5)
- Swift + SwiftUI / AppKit (mirroring cmux's stack for consistency)
- libghostty / GhosttyKit submodule reused from cmux
- Local MLX for embeddings (`nomic-embed-text`, ~30 MB on first run)
- `anthropic-tokenizer` Rust crate via Swift FFI
- FSEvents for filesystem watching
- SQLite local cache (memory hits, settings persistence)
- Cloudflare Workers + R2 for v1.2 atlas export sharing (post-MVP)

---

## 2. Goals & Non-Goals

### 2.1 v1 goals

1. Ship A · Memory Atlas, E · Context Inventory, L · Quota Bar as visible-by-default features.
2. Provide a Zen-style workspace sidebar with rename + alert indicator.
3. Bake the Aesthetic Engine into every surface (one consistent visual system).
4. Match cmux's terminal rendering performance — typing latency must not regress.
5. Offer per-pane focus dimming so multi-pane layouts have one clear visual anchor.
6. Background opacity + blur configurable in Settings.

### 2.2 v1 non-goals (explicitly deferred)

- K · Proof Chain feature (dropped during brainstorming).
- B · Agent Garden (dropped in early iteration).
- C · Branch Tree, D · Receipt, F-K alternative hero candidates (deferred).
- Codex CLI Memory Atlas integration (v1.1).
- Multi-session compare, atlas marketplace (v2).
- Hard context eviction (v1 ships read-only inventory; v1.5 ships soft eviction; v2 deep eviction).
- Predictive "~3 turns until limit" inventory model (dropped — user chose not to ship).
- Cross-platform (Linux/Windows).

### 2.3 Quality bars

- Restraint: no animated badges, no emoji icons, only one cyan-accented element on screen at a time.
- Performance: typing-latency-sensitive paths in cmux (`hitTest`, `forceRefresh`, `TabItemView`) must remain free of new work.
- Honest data: tokens shown to user must reconcile against Anthropic's `usage` field, not estimates alone.

---

## 3. Architecture

### 3.1 Reuse map

| Layer | Source | Notes |
|---|---|---|
| libghostty (renderer) | `cmux/ghostty` submodule | unchanged |
| GhosttyKit (Swift bindings) | cmux | unchanged |
| Workspace / Pane state | adapt cmux patterns | rename to nusto types |
| Notification queue | adapt cmux | simplified — no notification rings |
| Port scanner | adapt cmux | reused as-is for pane port chips |
| Multi-window controller | adapt cmux | reused; atlas data is global, drawer/quota are per-window |
| Settings file (`settings.json`) | adapt cmux structure | new path `~/.config/nusto/` |

### 3.2 New layers

| Component | Purpose |
|---|---|
| `MemoryAtlasStore` | Scans `~/.claude/**/*.md`, parses frontmatter + H2/H3, computes embeddings, builds graph |
| `ContextInventoryStore` | Hooks Claude stream-json output, runs anthropic-tokenizer, maintains shadow context state |
| `QuotaPoller` | FSEvents on `/tmp/open-island-rl.json` and `~/.codex/sessions/`, parses windows |
| `AestheticEngineKit` | Shared visual primitives: HUD frame, letterform tags, focus dim filter, spring physics |
| `SidebarController` | Hover-expand state machine (60 ↔ 240px), pin persistence, double-click rename |
| `BackgroundController` | Window opacity + blur via NSVisualEffectView; bridges Settings sliders to live windows |

### 3.3 Data flow

```
~/.claude/**/*.md            ──fs watch──▶  MemoryAtlasStore  ──▶  Atlas UI (⌘⇧M / sidebar MEM)
                                              │
                                              └ embeddings (MLX) ──▶ similarity edges

claude/codex pty stdout    ──parse stream-json──▶  ContextInventoryStore
                                              │           │
                                              │           └ tokenizer FFI
                                              │           │
                                              └──tool_use──┴──▶ E drawer (per-window)

~/.claude statusline JSON     ──FSEvents──▶  QuotaPoller  ──▶  Quota Bar (titlebar)
~/.codex/sessions/*.jsonl     ──FSEvents──▶  QuotaPoller
```

---

## 4. Hero Features

### 4.1 A · Memory Atlas

**Concept.** Render every memory file Claude can see (CLAUDE.md, auto-memories, global) as a force-directed graph. Make the invisible memory layer visible, editable, and shareable.

#### 4.1.1 Data sources (locked)

1. `~/.claude/CLAUDE.md` (global)
2. `<project>/CLAUDE.md` (per-project)
3. `~/.claude/projects/<encoded-cwd>/memory/*.md` (Claude-managed auto-memory; each file has frontmatter)

Codex CLI memory deferred to v1.1.

#### 4.1.2 Node granularity (locked)

- Each `.md` file = 1 node
- CLAUDE.md H2/H3 sections = sub-nodes (cluster around their parent file node)
- Auto-memory files stay file-level (single frontmatter unit)
- Expected ~250 nodes for a typical multi-project user

#### 4.1.3 Edges (locked)

- **Solid** edge: explicit references (markdown `[link](file)`, `see X.md`, mutual mentions)
- **Dashed** edge: embedding cosine similarity > 0.78
- Toolbar toggle: `show similarity` (default ON; user can disable noisy dashed edges)

#### 4.1.4 Clusters & visual encoding

- Primary cluster: by project (cwd) — soft radial-gradient bubble background per project
- Color = source type: blue = user-written CLAUDE.md / purple = Claude-managed auto-memory / green = global
- Node size = content length (logarithmic scale)
- Node brightness = 7-day hit count (v1: file mtime proxy; v1.5: real injection counts)
- Pinned nodes: white double-ring border
- Topic-based auto-cluster (HDBSCAN over embeddings) is a toolbar toggle, not default

#### 4.1.5 Interactions

| Input | Behavior |
|---|---|
| Single-click | Select node; right-side detail panel renders markdown |
| Double-click | Open file in cmux pane via user's `$EDITOR` |
| Right-click | Context menu: pin / copy ref / archive / delete / show in finder |
| Drag node A → B | Merge dialog (Haiku 4.5 proposes merged text; user edits; saves) |
| ⌘F | Global fuzzy search; result fly-to + highlight |
| ⌘scroll / pinch | Zoom; cluster labels appear at low zoom |
| Space + drag | Pan canvas |
| ⌘0 | Fit to screen |

#### 4.1.6 Editing model (locked)

Read-only view. Editing happens through external `$EDITOR` (double-click). FSEventStream watches memory directories and refreshes nodes with fly-in animation. **When editing an auto-memory file**, a toast warns "auto-managed by Claude — edits may be overwritten next session."

#### 4.1.7 Heat / hit tracking

- v1: file `mtime` + manual pin
- v1.5: hook Claude stream-json, scan each request's system prompt for which memory was injected; write hit counts to local SQLite with time-decay weighting

#### 4.1.8 Sharing roadmap

- v1: none
- v1.2: export selected subgraph as `.atlas.json`; import from file or URL
- v2: marketplace ("browse community atlases")

#### 4.1.9 Empty state

First-run users see a curated demo atlas with a CTA: "Run claude for 5 minutes to generate your first atlas." CTA opens current pane and runs an init prompt that has Claude scan the cwd and write CLAUDE.md.

#### 4.1.10 Embedding implementation

Local MLX runs `nomic-embed-text` (~30 MB on disk after first download). 384-dim vectors stored in SQLite. No network calls; no per-embedding cost.

#### 4.1.11 Surface modes (locked: 1, 3, 4, 5, 6)

| Mode | Trigger | Behavior |
|---|---|---|
| 1 — Full | `⌘⇧M` | Terminal spring-zooms back + blurs; atlas overlay covers main canvas; auto-focuses current workspace's cluster |
| 3 — Palette | `⌘K → "memory: ..."` | Fuzzy match results; ⏎ jump to atlas; ⌘⏎ insert ref into current terminal |
| 4 — Ambient | always-on status indicator | (subsumed into sidebar alerts since status bar removed; see §6.3) |
| 5 — Inline @ | type `@memory ...` in pane | Inline picker (mention-style); ⏎ inserts memory ID |
| 6 — Selection | right-click on terminal selection | "Save as memory" → modal with selected text pre-filled, project picker, description field |

Mode 2 (Zen drawer for atlas) was rejected. Mode 4 was originally a status bar widget but the status bar itself was removed in cleanup (§6.3); ambient awareness now lives only in sidebar tab alert dots.

---

### 4.2 E · Context Inventory

**Concept.** Render Claude's 200k context window as a navigable, browsable inventory: 5 categories, per-item token counts, cache hit/miss visual, tied to the focused pane.

#### 4.2.1 Five tracked categories

1. **System** — system prompt + tool definitions
2. **Memory** — atlas memories injected into this session
3. **Files** — files Claude has Read this session (grouped by path)
4. **Turns** — user + assistant messages (numbered)
5. **Tool Results** — Bash / Grep / Edit / etc. return contents

#### 4.2.2 Tokenizer (locked)

Two-layer:
1. **Live estimate** — `anthropic-tokenizer` Rust crate via Swift FFI; <2% error; computes per-item token count immediately as content arrives
2. **Reconciliation** — read `usage` field from Anthropic's stream-json after request completes; correct any estimates with >3% drift silently (no toast)

#### 4.2.3 Update timing (locked)

| Phase | Trigger | Behavior |
|---|---|---|
| ① Pre-flight | User presses **Enter** in prompt input | Tokenize the input buffer once; show pre-flight bar increment |
| ② Streaming | Each assistant chunk arrives | Tokenize delta; bar grows live |
| ③ Calibration | Request completes | Reconcile against `usage` field; correct silently |

Phase ① originally was real-time during typing; user moved to Enter-trigger to avoid touching cmux's typing-latency-sensitive paths. Bar still moves visibly during ② which is the hero moment.

#### 4.2.4 Granularity (locked)

Default folded view shows 5 category rows. Click `▸` to expand:
- Files: list by path with diff bars
- Turns: list by turn # with role badge
- Tool Results: collapsed view shows by tool name (`Read · 23 calls · 14k`); expand again shows per-call (`turn 3 · Read auth.ts · 8k`)

#### 4.2.5 Visual encoding (locked)

Three-section expanded panel (V1 Classic 3-col layout):
- Left: vertical gradient bar (green → amber → red top); threshold marks at 50% and 80%
- Center: category rows with cache-faded styling for cached items
- Right: suggestions panel ("evict X · −9k → 50%") with apply button

History sparkline at bottom of full mode shows context fill % across all turns of current session; `/clear` events marked with green dashed line.

#### 4.2.6 Cache hit / miss visual (Option A · faded — locked)

- Cached items rendered at `opacity: 0.45` with dashed left border (using the source-type color)
- Uncached items rendered solid with solid colored left border
- Top of expanded view: summary "146k total · 89k cached · 57k billable"

#### 4.2.7 Eviction model (locked)

- **v1**: read-only with actionable hints. Click ✕ on a chip → modal explains "/clear required — copy this command" with one-click copy. App does not mutate the session.
- **v1.5**: app silently runs `/clear` then re-injects everything except evicted items. Lossy (loses Anthropic prompt cache; next request slower + costlier).
- **v2**: deep hook — coordinate with Claude Code (PR upstream if accepted) for native selective eviction that preserves cache.

Predictive model ("~3 turns until limit") was dropped — user chose not to ship.

#### 4.2.8 Thresholds (locked)

| Range | State | Visual |
|---|---|---|
| < 50% | normal | default colors |
| 50-80% | attention | numbers slightly tinted |
| 80-95% | warn | bar amber zone, drawer pill amber |
| > 95% | urgent | drawer pulses red once, bottom-right toast fires (only first crossing per session) |

User can disable / adjust thresholds in Settings.

#### 4.2.9 Drawer layout (locked: B Tabbed strip)

Bottom drawer attached to window (not per-pane). When collapsed (default 30px tall):
```
[CLAUDE · main] → following focused pane │ [CTX 73%] [CACHE 61%] ━━━━━ │ ~3 TURNS · ⌘⇧C expand
```
Tab pills: `[CTX]` and `[CACHE]`. Active tab has cyan accent.

When expanded (`⌘⇧C` toggle): 3-column V1 layout grows upward into pane area (~130px tall).

#### 4.2.10 Multi-pane behavior (locked: B Global Focused Drawer)

Drawer is window-level, not per-pane. Always shows the **currently focused pane's** context. Source pill (e.g., `[CLAUDE · main]`) clarifies which pane.

#### 4.2.11 Drawer hide on non-AI pane (locked: V1 Hide)

When focus moves to a pane whose foreground process is `zsh` / `bash` / `vim` / browser / etc:
- Drawer slides out (spring physics, ~180ms ease-out)
- Pane grid expands into freed space
- When focus returns to a Claude/Codex pane, drawer slides back in

Detection: same foreground-process scan cmux already runs for port scanner / notification routing.

Edge cases (v1 deferred to v1.5):
- claude inside tmux: tmux is fg, drawer hides; v1.5 add tmux-pane detection
- SSH remote claude: v1.5 reuse cmux SSH stream; drawer reports remote data
- Deeply nested processes: default to "ancestor has claude/codex" check

#### 4.2.12 Surface modes (locked: 1, 3, 4)

| Mode | Trigger | Behavior |
|---|---|---|
| 1 — Full | `⌘⇧C` | Toggle drawer between collapsed strip and expanded V1 panel |
| 3 — Palette | `⌘K → "context: ..."` | Search items in current context; ⏎ jump to expanded view + highlight |
| 4 — Ambient | always-visible drawer | Drawer itself is the ambient indicator |
| 6 — Selection | right-click → "evict from context" | v1.5 only (when soft eviction lands) |

Mode 2 (Zen drawer) and Mode 5 (@context inline) explicitly skipped.

#### 4.2.13 Tool result granularity (locked)

Hybrid: collapsed shows by tool name; expanded shows per-call grouped by tool.

#### 4.2.14 Export inventory snapshot (locked v1)

Command palette `⌘K → "context: export"` writes current inventory state to `.json`. Useful for sharing setup or filing issues.

#### 4.2.15 Multi-session compare

Not in v1. v2 feature.

---

### 4.3 L · Quota Bar

**Concept.** Top titlebar always shows Claude + Codex subscription usage so the user can see their plan's health at a glance.

#### 4.3.1 Position (locked)

Titlebar right side, balancing macOS traffic lights on the left. No background box, no border, plain text — green percentage values, gray labels.

```
  ●●●                                      Claude  5h 8% | 7d 0% · Cx 0% / 5%
```

Rejected alternatives: dedicated thin row (B), bottom status bar (C), toolbar pill (D).

#### 4.3.2 Providers (locked)

Both Claude and Codex by default. Auto-hide a provider that's not detected (no `~/.claude/settings.json` statusline → no Claude bar; no `~/.codex/sessions/` → no Codex bar).

#### 4.3.3 Setup / installation flow (locked)

First app launch:
1. Detect `~/.claude/settings.json`. If no `statusLine.command` → modal: "Install Claude usage tracker (writes to settings.json, runs locally)" with `[Install]` / `[Skip]`.
2. If user already has a custom statusLine → wrap mode (preserve original at `_nustoOriginalStatusLine` key, mirror open-vibe-island pattern).
3. Codex needs no install — read `~/.codex/sessions/rollout-*.jsonl` directly.

#### 4.3.4 Click / hover behavior (locked)

- **Hover Claude region**: popover shows 5h window detail, 7d window detail, reset times, sparkline of past 7 days
- **Hover Codex region**: same
- **Click**: open Settings → Quota / Plans page

#### 4.3.5 Color thresholds (locked)

Two colors only, global judgment (any window over → entire bar turns red):
- < 90%: green
- ≥ 90%: red

#### 4.3.6 Refresh mechanism (locked)

- FSEventStream on `/tmp/open-island-rl.json` (Claude statusline cache)
- FSEventStream on `~/.codex/sessions/` (rollout JSONL files)
- 60-second polling fallback in case FSEvents misses an event
- Initial read at app launch

#### 4.3.7 Responsive layout (locked)

| Available titlebar width | Format |
|---|---|
| > 600 px | `Claude  5h 8% \| 7d 0% · Cx 0% / 5%` (full) |
| 300-600 px | `Claude  8% / 0% · Cx 0% / 5%` (drop 5h/7d labels) |
| < 300 px | 4 colored dots; full popover on hover |

#### 4.3.8 Implementation reference

`open-vibe-island` source at `/Users/quying/work/github/open-vibe-island`:
- `Sources/OpenIslandCore/ClaudeUsage.swift` — statusline + JSON parsing
- `Sources/OpenIslandCore/CodexUsage.swift` — rollout JSONL scanning
- `Sources/OpenIslandCore/ClaudeStatusLineInstallationManager.swift` — install + wrap logic

These can be vendored (license check first) or reimplemented identically.

---

## 5. Foundational Layers

### 5.1 Aesthetic Engine

#### 5.1.1 Color palette

```
Background:    #0a0a0f  (window)         #15151b  (surface)
Foreground:    #c0caf5  (primary text)   #565f89  (secondary)   #414868  (tertiary)

Accent (cyan): #7dcfff  — focused element only, max ONE per view
Alert (red):   #f7768e  — attention indicator only
Success:       #9ece6a
Warning:       #e0af68
Purple:        #bb9af7  (CLAUDE / memory)
Blue:          #7aa2f7  (CODEX / files)
```

Restraint principle: 90% of pixels are grayscale; cyan and red appear only on the single focused element and on alerts.

#### 5.1.2 Typography

- Primary: JetBrains Mono / SF Mono throughout
- Letter-spacing: 0.3-0.5px on body; 1.5-2px on uppercase tags
- Body: 12px, weight 500
- Section labels: 9-10px uppercase, weight 700

#### 5.1.3 HUD elements

- Corner brackets on outermost window only (not on every pane / chip)
- Scan-line micro-texture on backgrounds (very subtle, `repeating-linear-gradient`)
- Cyan top notch on E drawer (small horizontal anchor strip)
- Edge gradient on pinned sidebar (right edge cyan vertical gradient)

#### 5.1.4 Letterform tags

Replace icons with monospace uppercase codes inline:
- `CLAUDE` (purple) / `CODEX` (blue) / `SHELL` (gray) / `WEB` (purple-dim)
- `CTX` (cyan) / `CACHE` (green)
- `SYS` / `MD` / `FILE` / `TURN` / `TOOL` (in inventory rows)
- `MEM` (sidebar entry)

In the muted V1 final aesthetic, these are colored TEXT inline (no chip border, no background). Inside the expanded inventory panel, small `chip` style is permitted because they appear in dense lists.

#### 5.1.5 Indicators (locked: static)

- Red alert dot: STATIC. No pulse animation.
- Diodes on focused-pane indicator (the cyan dot beside CLAUDE in pane titlebar): static.
- Terminal cursor `▍`: step-blink (binary on/off, 1.1s cycle). Not pulse-fade.

#### 5.1.6 Pane focus dim (locked)

Unfocused panes:
```css
filter: saturate(0.35);
opacity: 0.5;          /* applied to titlebar + content + browser */
transition: filter 0.15s, opacity 0.15s;
```

Focused pane:
```css
box-shadow: inset 0 0 0 1px rgba(125,207,255,0.55);
```

Result: only the focused pane shows full color; alert dot (red) and quota bar still readable across all panes.

#### 5.1.7 Spring physics

Three places where motion is allowed:
1. Sidebar hover-expand: spring 60→240px (~220ms ease-out)
2. E drawer collapse / expand on AI pane swap (~180ms)
3. Atlas full-mode toggle (terminal blurs back / atlas zooms in, ~220ms)

All other transitions are simple 0.15s ease.

A "Reduce Motion" toggle in Settings disables all spring animations and the cursor blink.

---

### 5.2 Workspace Sidebar

#### 5.2.1 Behavior (locked)

- Default collapsed: 60px wide, shows just numbered tab placeholders
- Hover left edge for >200ms → expand to 240px (spring)
- Mouse leaves expanded sidebar → auto-collapse
- `⌘B` or click Pin button → pin open; persists across launches

#### 5.2.2 Pin button (locked: Option A · Sidebar Slot)

SVG icon, two states:

```svg
<!-- Unpinned: empty rectangle with vertical divider -->
<svg viewBox="0 0 16 16" fill="none">
  <rect x="2.5" y="3" width="11" height="10" rx="0.5" stroke="currentColor" stroke-width="1.4"/>
  <line x1="6" y1="3" x2="6" y2="13" stroke="currentColor" stroke-width="1.4"/>
</svg>

<!-- Pinned: rectangle with left third filled -->
<svg viewBox="0 0 16 16" fill="none">
  <rect x="2.5" y="3" width="11" height="10" rx="0.5" stroke="currentColor" stroke-width="1.4"/>
  <rect x="2.5" y="3" width="3.5" height="10" fill="currentColor"/>
</svg>
```

States:
- Unpinned: `color: #565f89` (gray); on hover `background: rgba(125,207,255,0.06)`
- Pinned: `color: #7dcfff`, `background: rgba(125,207,255,0.12)`, `border: 1px solid rgba(125,207,255,0.4)`. No glow.

#### 5.2.3 Tab style (locked: V3 single-line, no left icon)

- Single row, 32-34px tall
- Title fills row; renameable on double-click
- No icon block; no AI-running diode chips
- Right side: optional red alert dot (static, 6×6px) — **only** when something needs user attention

States:
- **Idle** (no AI activity, no notifications): title color `#565f89` (dim)
- **Active** (currently focused workspace): subtle `background: rgba(255,255,255,0.04)` + 2px left cyan accent line + brighter title `#ffffff`
- **Has alert** (waiting for input / new notification): static red dot on right
- **Hover**: light bg highlight

Accumulated unread count (number badge) was removed — only the binary dot is shown.

#### 5.2.4 Tab rename (locked)

- Double-click title → inline edit (input field replaces text, content selected, focused)
- ⏎ saves; ESC cancels; blur saves
- Right-click → context menu includes `Rename`
- Max length: 40 characters
- Persists immediately to settings file

#### 5.2.5 Sections

```
SPACES                              [pin button]
├ tab1 (idle)
├ tab2 (active, optional alert dot)
├ tab3
├ tab4
└ + NEW SPACE   (dashed border, gray text)

QUICK
└ Memory Atlas    ⌘⇧M
```

The QUICK section visually separates Memory Atlas access from the workspace list.

---

### 5.3 Pane Focus

Already covered in §5.1.6 (pane focus dim).

Focused pane has additional behaviors:
- E drawer auto-points at this pane's claude/codex session
- Sidebar QUICK MEM tab and ⌘⇧M atlas are scoped to focused pane's project
- Right-click Save-as-memory writes to focused pane's project

---

### 5.4 Background Customization

#### 5.4.1 Settings → Appearance section

Two sliders + one toggle:

| Setting | Range | Default | Effect |
|---|---|---|---|
| Window Opacity | 0-100% | 78% | Window background alpha |
| Background Blur | 0-40 px | 20 px | NSVisualEffectView Gaussian blur radius |
| Sidebar Inherits | on/off | ON | Sidebar bg uses same opacity + blur as window |

Three-tier preview block in the Settings page shows live result.

#### 5.4.2 Implementation

- Use NSVisualEffectView for native macOS blur
- Window controller exposes `windowOpacity` and `backgroundBlurRadius` Combine subjects
- Sidebar listens to same subjects when `sidebarInherits == true`; otherwise has its own pair

#### 5.4.3 Theme + Reduce Motion

- Theme: "Tokyo Night" only in v1 (locked palette per §5.1.1). Theme picker scaffolded for v2 multi-theme support.
- Reduce Motion toggle: disables spring animations + cursor blink.

---

## 6. Surface Integration

### 6.1 Keyboard shortcuts

| Shortcut | Action |
|---|---|
| `⌘⇧M` | Toggle Atlas full mode |
| `⌘⇧C` | Toggle Context drawer expansion |
| `⌘K` | Open command palette (see §9.1 risk — conflicts with cmux's clear-scrollback) |
| `⌘⇧K` | Clear scrollback (remapped from cmux's `⌘K`) |
| `⌘B` | Toggle sidebar pin |
| `⌘1` ~ `⌘9` | Switch workspace |
| `⌘N` | New workspace |
| `⌘T` | New pane in current workspace |
| `⌘D` | Split right |
| `⌘⇧D` | Split down |
| `⌘W` | Close pane |
| `⌘⇧W` | Close workspace |
| `⌘⇧N` | New window |
| `⌘ +` / `⌘ -` | Font size |
| `⌘ 0` | Reset font size (when no overlay is open; ⌘ 0 = fit-to-screen inside Atlas full mode) |
| `⌘ ,` | Settings |
| `⌘F` | Find (context-aware: terminal find when no overlay; atlas search when atlas open) |

### 6.2 Command palette routing (`⌘K`)

Single palette, prefix-routed:
- `memory: <query>` → Atlas search; ⏎ jump; ⌘⏎ insert ref into terminal
- `context: <query>` → Inventory search of files / turns / tool results in current focused pane's session; ⏎ jump to expanded inventory
- `pane: <query>` → switch focus to matching pane
- No prefix → fuzzy match across all sources, results grouped

### 6.3 Status / ambient layer

Removed in cleanup. There is no bottom status bar in v1.

Ambient cues live elsewhere:
- Quota Bar (titlebar) — subscription health
- E drawer (above pane area) — current session context
- Sidebar tab alert dots — workspaces needing user attention

### 6.4 Right-click (terminal selection)

Terminal text selection right-click adds:
- **Save as memory** (atlas Mode 6) — modal pre-fills selected text + project picker

Other entries (copy, copy as quote, find selection, etc.) inherit from cmux defaults.

### 6.5 Inline `@memory` references

Typing `@memory ` in a terminal pane triggers an inline picker (mention-style):
- Fuzzy match against atlas
- ↑↓ to select; ⏎ inserts memory ID (e.g., `@m_eff_4f9b`) into the pty input
- Claude / Codex instruction layer treats these IDs as strong references

No `@context` equivalent (context has no "insert" semantics).

---

## 7. Data & State Models

### 7.1 Memory Atlas

```
~/.claude/CLAUDE.md                                         (global)
<project>/CLAUDE.md                                         (project)
~/.claude/projects/<encoded-cwd>/memory/*.md                (auto-memory)
```

Each memory file is parsed for:
- frontmatter `name`, `description`, `type` (in auto-memory)
- markdown headers (H2/H3 → sub-nodes for CLAUDE.md)
- explicit references (markdown links + `see X.md` patterns)

Local SQLite at `~/.config/nusto/atlas.sqlite`:
- `memories` (id, path, content_hash, mtime, embedding_blob, hit_count, pinned, source_type)
- `edges` (from_id, to_id, type, weight)
- `clusters` (project_cwd, color, label)

Embedding refresh: on file change (FSEvents) + on first scan. Embedding uses MLX local pipeline.

### 7.2 Context Inventory

In-memory shadow state per Claude/Codex session:
- Map of category → list of items (system / memory / files / turns / tool_results)
- Each item: { id, content_hash, token_count, cached_token_count, last_seen_turn }
- Cache hit derived from Anthropic prompt cache reads in `usage` field

Persistence: `~/.config/nusto/sessions/<sessionId>.inventory.json` for export feature; replayable.

### 7.3 Quota Bar

Read-only consumers of:
- `/tmp/open-island-rl.json` — Claude (written by injected statusline script)
- Latest `~/.codex/sessions/rollout-*.jsonl` (highest mtime)

In-memory `QuotaSnapshot` updated on FSEvent + 60s timer.

---

## 8. Roadmap

### v1 (initial public release)

All §4 + §5 + §6 features. No commitment on weeks; user prioritized completeness.

### v1.1

- Codex CLI memory integration in Atlas
- Multimodal drop zone polish
- tmux-pane detection (improves drawer visibility logic)

### v1.2

- Atlas export / import `.atlas.json`
- Receipt generation for completed sessions (subset of original D · Receipt idea)

### v1.5

- Real memory hit tracking (hook stream-json system prompts)
- Soft context eviction (`/clear` + curated re-inject)
- Right-click "evict from context" (E mode 6 unlocks)
- SSH remote AI detection

### v2

- Atlas marketplace (browse + share community atlases)
- Cross-session inventory compare
- Deep eviction via Claude Code coordination (PR upstream)
- Theme system (multiple palettes)

---

## 9. Risks & Open Questions

### 9.1 Risks

1. **anthropic-tokenizer FFI complexity**: Swift FFI to Rust crate adds build setup; budget time for first integration.
2. **MLX embedding cold start**: First-run download of `nomic-embed-text` (~30 MB). Provide clear progress UI.
3. **Claude Code session resume semantics**: Some atlas/inventory features assume specific stream-json shape. If Anthropic changes the format, update parsers.
4. **Pin state persistence across multi-window**: cmux supports multiple windows; sidebar pin should be per-window in v1. Atlas data is global.
5. **Settings → Background blur on macOS**: NSVisualEffectView material has limited customization. Confirm 0-40px range is achievable; clamp if needed.
6. **Performance regression in cmux typing-latency-sensitive paths**: Be careful in `WindowTerminalHostView.hitTest()`, `TabItemView`, `TerminalSurface.forceRefresh()`. New nusto code must not run in those hot paths.
7. **Shortcut conflict with cmux defaults**: cmux uses `⌘K` for "Clear scrollback" and `⌘0` for "Reset font size". nusto repurposes `⌘K` for the command palette (industry standard from Linear / Notion / VS Code) and remaps clear-scrollback to `⌘⇧K`. `⌘0` becomes context-aware: terminal font reset when no overlay is open; fit-to-screen inside Atlas full mode. Document these clearly in onboarding so cmux users don't get confused.

### 9.2 Open questions (do not block spec acceptance)

1. **Codex memory file format** — TBD when v1.1 lands. Defer until the v1 ships.
2. **Atlas sharing format** — `.atlas.json` schema; defer to v1.2.
3. **Settings → Appearance bundling** — does Reduce Motion also disable the focus dim transition? Tentative: yes.
4. **Multi-window atlas behavior** — windows show shared atlas data, but each window's sidebar pin / drawer state is independent. Confirm on implementation.

---

## 10. References

### 10.1 Source repositories

- cmux: `/Users/quying/work/github/cmux` — Ghostty integration, workspace patterns
- open-vibe-island: `/Users/quying/work/github/open-vibe-island` — Quota Bar implementation reference

### 10.2 External docs

- Anthropic prompt caching: <https://docs.anthropic.com/en/docs/prompt-caching>
- Claude Code statusLine: <https://docs.anthropic.com/en/docs/claude-code/statusline>
- Codex CLI session format: read existing rollout JSONL files in `~/.codex/sessions/`
- Tokyo Night palette: <https://github.com/folke/tokyonight.nvim>
- nomic-embed-text on MLX: <https://huggingface.co/mlx-community/nomic-embed-text-v1.5>

### 10.3 Visual mockups

Mockups produced during brainstorming live at `.superpowers/brainstorm/26766-1777688321/content/`. Key references:
- `final-locked.html` — main integrated view (V1 muted, pre-final-cleanup)
- `v1-with-dim-unfocus.html` — focus-dim variant locked
- `settings-and-bg.html` — Settings → Appearance + Tab Rename
- `sidebar-pin-icons.html` — Pin SVG variants (Option A locked)

---

## Appendix A · Letterform tag reference

| Tag | Color | Where used |
|---|---|---|
| `CLAUDE` | purple `#bb9af7` | pane titlebar, atlas node detail, drawer source |
| `CODEX` | blue `#7aa2f7` | pane titlebar, drawer source |
| `SHELL` | gray `#565f89` | pane titlebar (zsh / bash / fish) |
| `WEB` | purple-dim `#bb9af7` (lower opacity) | pane titlebar (browser pane) |
| `CTX` | cyan `#7dcfff` | drawer tab, inventory header |
| `CACHE` | green `#9ece6a` | drawer tab |
| `MEM` | purple `#bb9af7` | sidebar QUICK row |
| `SYS` | purple | inventory row (system prompt) |
| `MD` | yellow `#e0af68` | inventory row (CLAUDE.md) |
| `FILE` | blue `#7aa2f7` | inventory row (Read content) |
| `TURN` | green `#9ece6a` | inventory row (conversation) |
| `TOOL` | gray `#565f89` | inventory row (tool results) |

## Appendix B · Decision log (high-level)

Brainstorming session 2026-05-01 explored:
- Initial hero candidates A-E; user picked A + E + B
- Re-evaluated B (Agent Garden) — dropped after styling exploration
- Second hero candidates F-K; user picked K · Proof Chain
- Re-evaluated K — dropped (final hero set is A + E + L + Aesthetic + Sidebar)
- Sidebar tab style went through three iterations: V1 two-line → V3 single-line → V3 + no icons + alert-only
- Bottom drawer went through three iterations: per-pane → tabbed per-pane → global focused
- Pin icon went through pushpin → 4 SVG alternatives → Sidebar Slot
- Visual restraint went through full-color → muted → muted + dim-unfocused

Final aesthetic principle: **only the focused element and items needing attention carry color; everything else recedes.**
