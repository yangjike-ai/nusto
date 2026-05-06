# Pane popovers & subagents — design

**Status**: design (brainstorm complete, awaiting user review)
**Date**: 2026-05-06
**Scope**: Four pane-level UI features sharing a common visual treatment.

1. **Right-click / two-finger context menu** in terminal panes, mirroring Ghostty's pane menu (Copy/Paste · Split R/L/D/U · Reset Terminal). Replaces the existing 3-item `menu(for:)`.
2. **CC subagents display** — a footer chip badge + scrollable popover showing in-flight and recently-finished `Task` tool runs, parsed from the active Claude Code transcript.
3. **Context popover redesign** — sectioned/collapsible categories, single expand-all toggle, shimmer loading state when token usage is unavailable, ≥80% high-usage warning, no ESC hint, no `◢◤` decorative header.
4. **Model / Effort switcher** — clickable model and effort labels in the CC pane footer that open separate frosted popovers; selection injects the corresponding `/model` or `/effort` command into the active pane.

**Out of scope**:

- Codex support for Feature 4 (left as read-only labels until Codex CLI's slash-command argument behavior is verified separately).
- Multi-pane / workspace-wide aggregation of subagents (Feature 2 is per-pane).
- Persistence of subagent history across CC restarts (P scope: session-only).
- Surfacing the parent's "Save as memory…" pasteboard hook through any other affordance — the underlying handler stays wired (notification still posts) but the menu entry is removed.
- TUI mouse-mode menu modifier-override discoverability (we match Ghostty's hold-modifier behavior; no in-app hint).
- Per-subagent transcript ingestion (reading the sub-session's own JSONL to discover its actual model). Model column uses the input override if present, otherwise inherits parent's model — see §3.4.
- Eviction suggestions in the redesigned context popover (the existing `EvictSuggestPanel` remains as it is in `ContextPopoverContent.swift`, only the surrounding chrome and category list are restyled).

---

## 1. Decisions log

| Topic | Decision | From options |
| --- | --- | --- |
| Visual material | NSVisualEffectView `.hudWindow` for all 4 new popovers; replaces opacity+scanline pattern in Context popup | A unified, B Feature-1-only, C hybrid, D other |
| F1 menu items | 7 strict-Ghostty items in 3 groups; remove "Save as memory…" | confirmed |
| F1 backend | Add `splitLeft` / `splitUp` to `PaneTree` | needed (only right/down exist) |
| F1 Reset semantics | Send RIS (`ESC c`) — reset emulator state, keep PTY/shell | confirmed (match Ghostty) |
| F1 TUI mouse-mode | Respect TUI mouse reporting; menu only when TUI doesn't claim right-click; modifier override matches Ghostty | A respect, B always-show, C preference toggle |
| F2 placement | C — small footer badge + frosted popover (not inline strip) | A footer expansion, B sidebar nest, **C** badge+popover |
| F2 badge visibility | B — show whenever this CC session has had any subagent | A only-when-running, **B** session-lifetime |
| F2 popover content | Z — running pinned + all session subagents, max-height + scroll | X last-5, Y last-10, **Z** all |
| F2 lifecycle | P — current CC session only | **P** session, Q 24h |
| F2 `[model]` source | Task input override → fallback parent session model | confirmed |
| F2 visuals | × red+dim on failure; live counter (1s) for running; newest-first sort | confirmed |
| F3 layout variant | 2 — sectioned/collapsible | 1 compact, **2** sectioned, 3 forensic two-pane |
| F3 toggle button | Single button, default icon = expand-all (initial state is all-collapsed) | confirmed |
| F3 toggle icon | B — two horizontal lines + center arrow (SVG) | A double-chevron, **B** spread/compress, C tree-trio |
| F3 loading threshold | 5 s since last `usage` event → shimmer | A 3s, **B** 5s, C 10s |
| F3 high-usage cue | ≥80% → orange bar + orange number | confirmed |
| F3 expand-state persistence | Remembered for the session, not on disk | confirmed |
| F4 Codex support | A — CC only in v1; Codex labels stay read-only | **A**, B inject `/model`-no-arg, C inject `/model <arg>` |
| F4 model list | Z — main `opus`/`sonnet`/`haiku`/`default`, More aliases collapsed | X 5-only, Y all-flat, **Z** 4 + More |
| F4 effort list | All 6 levels (`low`/`medium`/`high`/`xhigh`/`max`/`auto`); xhigh greyed on Opus 4.6 / Sonnet 4.6 | confirmed |
| F4 effort visibility for non-effort models | Hide the "· effort" segment entirely (not even rendered) | **A** hide, B show all-greyed |
| F4 trigger | Two separate popovers, click model → Model popover, click effort → Effort popover | A unified, **B** separate (effort needs to react to current model) |
| F4 update strategy | No optimistic update; footer only changes when transcript reports new model/effort | confirmed |
| F4 list source | Pulled verbatim from `code.claude.com/docs/en/model-config`, not hardcoded fabrications | confirmed |

---

## 2. Cross-cutting visual treatment

All four new popovers / menus share one material specification.

### 2.1 Material

```swift
// new file: Sources/Aesthetic/FrostedPopover.swift
struct FrostedPopover<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        content()
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(VisualEffect(material: .hudWindow, blending: .behindWindow))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.55), radius: 30, x: 0, y: 22)
    }
}
private struct VisualEffect: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blending: NSVisualEffectView.BlendingMode
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material; v.blendingMode = blending; v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}
```

The right-click menu (Feature 1) uses an `NSMenu` and inherits AppKit's native menu material — we don't need a SwiftUI wrapper for it. The other three popovers (F2/F3/F4) are SwiftUI popovers and use `FrostedPopover`.

### 2.2 Tokens / palette

The brand purple `#c79bff` already exists in the asset catalog and is used for accents (current row, focus ring, expand-toggle hover). The blue `#a8bfee` is used for AI-flavor chips and clickable model labels. Orange warning `#ffb678` is added for the ≥80% context cue (no asset entry needed; a single `Color(red:1, green:.71, blue:.47)` literal in the bar's gradient suffices since this color appears nowhere else).

### 2.3 Removal of `◢◤` and ESC hint

`ContextPopoverContent.swift` lines 96–106 (header) get rebuilt in §5.4. The literal strings `"◢◤ CONTEXT · …"` and the `ESC` hint pill are deleted; nothing else references them (verified — see §5.5 testing).

---

## 3. Feature 2 · CC subagents display

### 3.1 Architecture

```
ClaudeTranscriptScanner (existing)
        │
        │  byte-level FSEvents tail of JSONL
        ▼
ClaudeStreamParser  (extended)
        │
        │  emits: .subagentDispatch, .subagentResult, .usage, ...
        ▼
SubagentRunStore  (new ObservableObject, per-pane)
        │
        │  publishes [SubagentRun] sorted (running first, newest-completed next)
        ▼
PaneFooterBar  (new badge + popover)
```

### 3.2 Data model

```swift
// new file: Sources/Context/Subagent/SubagentRun.swift
struct SubagentRun: Identifiable, Equatable {
    let id: String                  // tool_use id from JSONL
    let type: String                // input.subagent_type (e.g. "general-purpose")
    let modelLabel: String          // input.model if present, else parent session model
    let description: String         // input.description (first line, ≤120 chars)
    let startedAt: Date
    var finishedAt: Date?           // nil while running
    var isError: Bool = false
    var status: Status {
        guard let _ = finishedAt else { return .running }
        return isError ? .failed : .done
    }
    enum Status { case running, done, failed }
}
```

Duration:

- Running: `Date().timeIntervalSince(startedAt)` recomputed every 1 s by a per-pane timer that the popover starts when it opens (and the badge runs whenever the count > 0). The timer is cancelled when no subagent is running.
- Done / failed: `finishedAt − startedAt`, formatted with the existing `DurationFormatter` if one exists; otherwise inline `"\(seconds)s"` for <60s, `"\(min)m \(sec)s"` for ≥60s.

### 3.3 Parser extension

In `Sources/Context/Streaming/ClaudeStreamParser.swift` extend `parseLine()` (currently lines 20-75) to recognize `tool_use` blocks where `name == "Task"`:

- Emit `StreamEvent.subagentDispatch(SubagentDispatch(id, subagentType, model, description, prompt, ts))` where `ts` is the JSONL line's `timestamp`.
- For every `tool_result` whose `tool_use_id` matches a previously-seen `Task` dispatch, emit `StreamEvent.subagentResult(id, isError, ts)`.

`StreamEvent` (Sources/Context/Streaming/StreamEvent.swift) gains the two new cases. `StreamObserver` adds matching method stubs (`onSubagentDispatch` / `onSubagentResult`) defaulted to no-op so existing observers compile unchanged.

### 3.4 Model column resolution

The Task tool's input may carry an explicit `model` field (the system prompt of this very conversation says: "Optional model override for this agent. Takes precedence over the agent definition's model frontmatter. If omitted, uses the agent definition's model, or inherits from the parent."). Resolution order:

1. `dispatch.input.model` if present and non-empty → use as-is (e.g. `"opus"`, `"sonnet"`).
2. Otherwise read `aiModelByPaneId[paneId]` from `PaneAIRegistry` — the parent session's last observed model — and prettify via the existing `prettyModel()` helper.
3. If neither is known, fall back to literal `"—"`.

We do **not** open the subagent's own JSONL transcript to discover the actual model used. That work is non-trivial (no tool_use_id ↔ sub-session-id mapping in the parent transcript) and rare in practice. Listed in Out of Scope.

### 3.5 Store

```swift
// new file: Sources/Context/Subagent/SubagentRunStore.swift
@MainActor
final class SubagentRunStore: ObservableObject {
    @Published private(set) var runs: [SubagentRun] = []
    @Published private(set) var hasEverHadRuns: Bool = false

    var runningCount: Int { runs.filter { $0.status == .running }.count }
    var totalCount: Int { runs.count }

    func ingestDispatch(_ d: SubagentDispatch, parentModel: String?) { ... }
    func ingestResult(_ r: SubagentResult) { ... }
    func reset() { runs = []; hasEverHadRuns = false }   // called on session change
}
```

One store instance per pane, owned by the `PaneAIRegistry` (a new `@Published var subagentStores: [UUID: SubagentRunStore]`). `ClaudeTranscriptScanner` already has a per-pane subscriber path; we hand it the matching store to forward `.subagentDispatch` / `.subagentResult` to.

Sort order in the published `runs`: running first (newest-dispatched at top), then completed (newest-finished at top). Stable.

### 3.6 Session boundary detection

A new CC session in the same pane is detected when `ClaudeTranscriptScanner` switches to a different `.jsonl` path (CC creates a new file per session). On switch, the scanner calls `store.reset()`. Same logic that `ContextInventoryStore` already uses for token resets — see existing wiring; we attach the same lifecycle.

### 3.7 UI

Three components:

#### 3.7.1 Footer badge

Added to `PaneFooterBar.FooterRow` between the chip and the model label (after the chip on the left), only when `subagentStore.hasEverHadRuns`:

```swift
SubagentBadge(running: store.runningCount, total: store.totalCount)
    .onTapGesture { isSubagentPopoverOpen.toggle() }
    .popover(isPresented: $isSubagentPopoverOpen, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
        SubagentPopoverContent(store: store).frame(width: 360)
    }
```

Visual: an `⚙` glyph + count, in a small pill identical to the existing AI chip's metrics. When `runningCount > 0`, shows `runningCount`; when 0 but `totalCount > 0`, shows a static "·" dot to communicate "had subagents this session".

#### 3.7.2 Popover content

```swift
struct SubagentPopoverContent: View {
    @ObservedObject var store: SubagentRunStore
    var body: some View {
        FrostedPopover {
            VStack(alignment: .leading, spacing: 8) {
                header
                ScrollView { rows }
                    .frame(maxHeight: 280)
            }
        }
    }
    private var rows: some View {
        ForEach(store.runs) { run in SubagentRow(run: run) }
    }
}
```

Row format (from the user's screenshot reference): `<icon>  <type>  [<model>]  <description>  <duration>`.

- Icon: ✓ green for done, × red (`Color(red:1, green:0.36, blue:0.31)`) for failed, ⟳ purple pulsing for running (1.4s ease-in-out, opacity 1↔0.4).
- Type: brand purple `#c79bff`, monospace.
- Model: dim-gray secondary `#909abc`, monospace, in brackets.
- Description: primary text color, truncated to one line with tail ellipsis. Full description shown via SwiftUI `.help()` tooltip.
- Duration: dim-gray, tabular numerals, right-aligned.
- Failed rows additionally render at 60% opacity to fall back into background.

Empty state isn't possible (badge hides when `!hasEverHadRuns`).

#### 3.7.3 Live counter

When the popover is visible AND `runningCount > 0`, a `TimelineView(.periodic(from: .now, by: 1.0))` wraps the running rows so duration text repaints every second. When the popover is closed, no timer runs (badge text doesn't include duration; only the popover does).

### 3.8 Error handling

- Malformed `tool_use` JSON (missing `subagent_type`): skip the line; log `os_log(.debug)` once per pane.
- Orphan `tool_result` (no matching dispatch): ignore.
- Dispatch with no eventual `tool_result`: stays in "running" forever in the popover, which is correct — CC may still be running the subagent. If the user kills CC, the next session's `reset()` clears it.

### 3.9 Testing

`Tests/SubagentRunStoreTests.swift`:

1. Dispatch + result ingestion produces `done` row.
2. `is_error: true` ingestion produces `failed` row.
3. Model resolution: input override wins; absence falls to parent model; absence of both → `"—"`.
4. Dispatch without result stays `running` indefinitely.
5. `reset()` clears runs and `hasEverHadRuns`.
6. Sort order: running first, completed by newest finish time.

Snapshot test (manual, not in CI): render `SubagentPopoverContent` with synthetic runs covering all three statuses; eyeball ✓ / ⟳ / × icons and frosted background.

---

## 4. Feature 1 · Right-click context menu

### 4.1 Scope

Replace the `menu(for:)` implementation at `Sources/Terminal/GhosttyTerminalView.swift:482-498`. Resulting menu (3 groups):

```
Copy                          ⌘C
Paste                         ⌘V
─────────────────
Split Right                   ⌘D
Split Left                  ⌥⌘D
Split Down                  ⌘⇧D
Split Up                   ⌥⌘⇧D
─────────────────
Reset Terminal
```

(Keyboard shortcuts shown next to each menu item come from `Sources/Shortcuts` registry. If a binding isn't yet defined for `splitLeft`/`splitUp`, the menu item still renders — just without a `keyEquivalent` — and the binding can be added in a follow-up; the menu must not advertise an unbound shortcut.)

### 4.2 Backend additions

`Sources/Pane/PaneTree.swift` already has `splitRight(of:with:)` at line 42 and `splitDown(of:with:)` at line 50. Add:

```swift
func splitLeft(of paneId: PaneID, with newPane: PaneNode) -> Bool {
    insertSibling(at: paneId, side: .leading, axis: .horizontal, newPane)
}
func splitUp(of paneId: PaneID, with newPane: PaneNode) -> Bool {
    insertSibling(at: paneId, side: .leading, axis: .vertical, newPane)
}
```

(The body uses the same private `insertSibling` already used by splitRight/splitDown but with the leading side. If `insertSibling` doesn't yet take a side parameter, refactor it once and call from all four.)

`WorkspaceController.swift:96-102` (the pair that wires user-facing actions to splitRight/Down) gets two more functions following the same pattern.

### 4.3 TUI mouse-mode behavior

Ghostty itself only suppresses its menu when the running TUI has enabled mouse reporting (e.g., `\x1b[?1006h`). We mirror this:

```swift
override func menu(for event: NSEvent) -> NSMenu? {
    // If the TUI claims mouse and the user didn't override with a modifier,
    // forward the event and return nil so AppKit doesn't pop a menu.
    let mouseReporting = surface?.mouseReportingActive ?? false
    // Modifier override: exact key (Control / Option / Shift) is whichever
    // Ghostty itself uses; verified by reading Ghostty's input handler during
    // impl. Default placeholder: Control.
    let modifierOverride = event.modifierFlags.contains(.control)
    if mouseReporting && !modifierOverride {
        return nil
    }
    return buildMenu()
}
```

`TerminalSurface.mouseReportingActive: Bool` is a new computed property reading ghostty's internal mouse-mode state (binding via `ghostty_surface_mouse_event_reporting` or equivalent — exact symbol resolved during impl). If the binding doesn't exist, we fall back to "always show menu" and note as a follow-up. Same fallback applies if the modifier-key match against Ghostty's actual override key turns out to differ from the placeholder.

### 4.4 Reset Terminal

Sends RIS via the existing `sendText` path:

```swift
@objc private func resetTerminalAction(_ sender: Any?) {
    surface?.sendText("\u{001B}c")
}
```

This is the same byte sequence Ghostty's own Reset action sends. PTY and shell session are untouched. If the running shell has its own state (like fish shell prompts), it redraws on the next input — same behavior as Ghostty.

### 4.5 Removal of "Save as memory…"

The `saveSelectionAsMemoryAction` selector and its `NotificationCenter.post(.nustoSaveSelectionAsMemory…)` call (line 507-514) stay in place — only the `NSMenuItem` is removed. The notification handler (which lives elsewhere; verify in §4.7) remains so a future palette command or shortcut can re-expose it without re-plumbing.

### 4.6 Trackpad two-finger click

Already handled by AppKit: a two-finger tap on a trackpad sends an `NSRightMouseDown` event by default when `NSGestureRecognizer` isn't intercepting, which causes `menu(for:)` to be called. No nusto code change needed.

### 4.7 Testing

- Unit: `PaneTreeTests` add `testSplitLeft_insertsSiblingOnLeadingSide`, same for `splitUp`.
- Manual: right-click on selected text (Copy/Paste appear); right-click on empty area (only Paste & splits & reset); right-click inside `vim` after `:set mouse=a` (no menu unless ⌥); right-click after Reset Terminal (terminal cleared, prompt redrawn, shell session intact).
- Smoke: `docs/smoke-test.md` gets a new bullet for these paths.

---

## 5. Feature 3 · Context popover redesign

### 5.1 Files touched

- `Sources/Pane/ContextPopover/ContextPopoverContent.swift` — full rewrite (header + body + chrome).
- `Sources/Pane/ContextPopover/CategoryList.swift` — kept; row visual gets a subtle restyle (mini bar inside the row right edge, brand-purple chevron, lighter dividers); collapsible behavior unchanged.
- `Sources/Pane/ContextPopover/InventoryRow.swift` — kept; tighten font sizes, colors per the new palette.
- `Sources/Pane/ContextPopover/EvictSuggestPanel.swift` — kept untouched (out of scope).
- `Sources/Pane/PaneFooterBar.swift:247-329` — CTX segment gets the new loading state hooks (§5.3) and the ≥80% orange gradient.
- New: `Sources/Aesthetic/FrostedPopover.swift` (see §2.1).
- New: `Sources/Pane/ContextPopover/ExpandAllToggle.swift` (the icon button; rendered with SwiftUI `Canvas`, not raster).

### 5.2 New header

```swift
HStack(alignment: .firstTextBaseline, spacing: 8) {
    Text(formatTokens(store.totalTokens))           // "124.3k"
        .font(.system(size: 22, weight: .semibold))
    Text("\(store.fillPercent)%")                   // "62%"
        .foregroundStyle(.secondary)
    Spacer()
    Text("/ \(formatTokens(store.contextWindowMax))")  // "/ 200k"
        .font(.system(size: 11.5))
        .foregroundStyle(.tertiary)
    ExpandAllToggle(allExpanded: $allExpanded)      // §5.5
}
```

Then the existing horizontal CTX bar full-width below (one continuous bar, not stacked-by-category in the redesigned popup — the segmented stack from variant 1 is rejected).

`formatTokens(_:)`: 1234 → "1.2k", 124300 → "124.3k", 1234567 → "1.23M". Existing helper if present; otherwise add to `ContextItem.swift` or a small `TokenFormatter.swift`.

### 5.3 Loading state

The store needs an explicit "fresh data" signal. Add to `ContextInventoryStore` (Sources/Context/State/ContextInventoryStore.swift):

```swift
@Published private(set) var lastUsageEventAt: Date? = nil

var isLoading: Bool {
    guard let last = lastUsageEventAt else { return true }
    return Date().timeIntervalSince(last) > 5.0
}
```

`ingest(usage: …)` updates `lastUsageEventAt = Date()` and the existing token fields. Nothing else changes.

Components consume `isLoading`:

- **Footer CTX segment** (`PaneFooterBar.swift`) — when `isLoading`:
  - Bar fill replaced with a `LinearGradient` shimmer overlay (200%-wide gradient, 1.6s linear infinite) on a flat 7%-white track.
  - Number replaced with `"—%"` in `.tertiary` color.
  - A 5×5 `Circle()` in brand purple animates `opacity 1 ↔ 0.45` every 1.4s.
- **Popover header** (`ContextPopoverContent`) — when `isLoading`:
  - "124.3k" and "62%" are replaced with skeleton bars (a small `Rectangle().fill(shimmer)` of fixed widths 60pt and 30pt).
  - Bar full width is the same shimmer.
  - Category list rows render as 4 skeleton rows (no real data); chevrons greyed.
  - `ExpandAllToggle` is `.disabled(true)` and 40% opacity.

The `isLoading` flag is reactive: when a fresh `usage` event lands, the store publishes a change and SwiftUI swaps from skeleton to real values. No snapshot lag tolerance — the moment data is ≤5s old, we show real values.

A single `Timer.publish(every: 1.0, on: .main)` driving a `@Published` Date in the store is enough to keep `isLoading` recomputing without per-frame work.

### 5.4 ≥80% high-usage warning

In the footer's CTX bar (`PaneFooterBar.swift`), the existing `LinearGradient(.blue → .purple)` becomes:

```swift
let bar: LinearGradient = pct >= 80
    ? LinearGradient(colors: [Color(red:1, green:0.55, blue:0.47),
                              Color(red:1, green:0.71, blue:0.47)],
                     startPoint: .leading, endPoint: .trailing)
    : LinearGradient(colors: [.brandBlue, .brandPurple],
                     startPoint: .leading, endPoint: .trailing)
let pctColor: Color = pct >= 80 ? Color(red:1, green:0.71, blue:0.47) : .primary
```

Same condition applies in the popover header `pct` text. No animation transitions — direct swap.

### 5.5 Expand/collapse-all toggle

`ExpandAllToggle` is a single `Button` cycling a `@Binding var allExpanded: Bool`:

```swift
struct ExpandAllToggle: View {
    @Binding var allExpanded: Bool
    var body: some View {
        Button(action: { withAnimation(.easeInOut(duration: 0.10)) { allExpanded.toggle() } }) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.04))
                RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                ToggleIcon(expanded: allExpanded)   // SVG B: spread/compress double-line + arrow
                    .frame(width: 12, height: 12)
            }
            .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .onHover { hovering in /* tint background to brand purple .18 */ }
        .help(allExpanded ? "Collapse all" : "Expand all")
    }
}
```

Icon (variant B) drawn from two horizontal `Path`s + a center arrow:

```swift
struct ToggleIcon: View {
    let expanded: Bool
    var body: some View {
        Canvas { ctx, size in
            // top line, bottom line — same in both states
            // arrow direction flips
        }
    }
}
```

The two `<details>` rows in `CategoryList.swift` already track per-category `isExpanded` state. They observe a parent `@Binding var allExpanded` and snap to that value when it changes. The user can still expand/collapse individual sections after using the global toggle — those return the global toggle to a "mixed" state visually equivalent to whichever side has more closed sections (kept simple: the toggle's icon reflects the last user action, not a derived state).

State persistence: `allExpanded` and per-category `isExpanded` live as `@State` on `ContextPopoverContent`. They survive the popover being closed/reopened only as long as the parent `PaneFooterBar` instance is alive (which it is for the pane's lifetime). Quitting nusto resets to all-collapsed default.

### 5.6 Removed UI

`ContextPopoverContent.swift`:

- `Text("◢◤ CONTEXT · …")` header pill (current line 96-101).
- `ESC` hint pill (current line 103-106).
- Any code that constructs the segmented per-category top bar in the header. The new header only has number + percent + max + toggle.

`grep -nR "◢◤" Sources/` should return zero hits after this change.

### 5.7 Testing

- Unit: `ContextInventoryStoreTests` add `testIsLoading_returnsTrueBeforeFirstUsage`, `testIsLoading_returnsFalseWithin5sOfUsage`, `testIsLoading_returnsTrueAfterStaleUsage` (use injectable clock).
- Snapshot (manual): take screenshots of footer + popover in 4 states — fresh, loading, ≥80%, all-expanded — to compare against the mockups in `.superpowers/brainstorm/55530-1778077014/content/feature3-*.html`.
- Smoke: cold-launch a CC pane, verify the CTX segment shows skeleton (not "0%") for the 5 seconds before the first usage event arrives. Then disconnect network mid-stream, wait ≥5 s, verify it returns to skeleton without flicker.

---

## 6. Feature 4 · Model / Effort switcher (CC-only)

### 6.1 New components

- `Sources/Pane/ModelSwitcher/ModelOptions.swift` — static lists, values verbatim from `code.claude.com/docs/en/model-config`.
- `Sources/Pane/ModelSwitcher/ModelPopoverContent.swift` — Model popover view.
- `Sources/Pane/ModelSwitcher/EffortPopoverContent.swift` — Effort popover view.
- `Sources/Pane/PaneFooterBar.swift` — model and effort labels become buttons (CC-only).

### 6.2 Static lists

```swift
// ModelOptions.swift
struct ModelAlias { let alias: String; let description: String }

// Visible by default in the Model popover:
static let primaryModels: [ModelAlias] = [
    .init(alias: "opus",    description: "Opus 4.7"),
    .init(alias: "sonnet",  description: "Sonnet 4.6"),
    .init(alias: "haiku",   description: "Haiku 4.5"),
    .init(alias: "default", description: "account default"),
]

// Behind the "More aliases" disclosure:
static let extendedModels: [ModelAlias] = [
    .init(alias: "opusplan",    description: "opus → sonnet"),
    .init(alias: "opus[1m]",    description: "opus · 1M ctx"),
    .init(alias: "sonnet[1m]",  description: "sonnet · 1M ctx"),
    .init(alias: "best",        description: "most capable"),
]

struct EffortLevel { let name: String; let description: String? }

static let effortLevels: [EffortLevel] = [
    .init(name: "low",    description: nil),
    .init(name: "medium", description: nil),
    .init(name: "high",   description: nil),
    .init(name: "xhigh",  description: "Opus 4.7 only"),
    .init(name: "max",    description: "session-only"),
    .init(name: "auto",   description: "model default"),
]
```

These lists are reviewed each time the design doc is touched. If CC docs add a new alias or effort level, this file is the single point of update.

### 6.3 Model-effort compatibility

```swift
enum EffortSupport {
    case full       // Opus 4.7 → all 5 levels
    case noXhigh    // Opus 4.6, Sonnet 4.6 → low/medium/high/max (no xhigh)
    case none       // others (haiku, default-when-resolves-to-haiku, future) → no effort
}

func effortSupport(for modelLabel: String) -> EffortSupport {
    let lower = modelLabel.lowercased()
    if lower.contains("opus 4.7") { return .full }
    if lower.contains("opus") || lower.contains("sonnet") { return .noXhigh }
    return .none   // haiku, default (resolved-haiku tier), unknown
}
```

`modelLabel` is the prettified string shown in the footer (e.g., `"Opus 4.7"`, `"Sonnet 4.6"`). It comes from `aiModelByPaneId[paneId]` via existing `prettyModel()`. When it's nil, treat as `.full` (we don't have enough info to gray anything; if user picks an unsupported level CC will fall back).

The footer:

- If `effortSupport == .none` → the `· effort` segment is not rendered at all (no clickable area, no spacing).
- Otherwise → segment renders, `aiEffortByPaneId[paneId] ?? "auto"` is shown, clickable.

### 6.4 Popover triggers

In `PaneFooterBar.swift` the model `Text` becomes a `Button`:

```swift
Button(prettyModel(modelString)) { isModelPopoverOpen.toggle() }
    .buttonStyle(.plain)
    .onHover { setUnderlineDashed($0) }   // visual: 1pt dashed brand-blue underline
    .popover(isPresented: $isModelPopoverOpen, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
        ModelPopoverContent(currentAlias: detectedAlias, onPick: pickModel)
            .frame(width: 240)
    }
```

Same pattern for the effort label. Mutual exclusion: `isModelPopoverOpen.didSet` closes the effort popover, and vice versa, with a 120ms `.easeInOut` opacity transition (`withAnimation`).

`detectedAlias` is the alias-form of the current model when it's a known alias; otherwise we fall back to the full prettified name (e.g., model is a custom Bedrock ARN — picker still functions but no row is highlighted).

### 6.5 Picker rows

```swift
struct ModelPopoverContent: View {
    let currentAlias: String?
    let onPick: (String) -> Void
    @State private var moreOpen = false
    var body: some View {
        FrostedPopover {
            VStack(alignment: .leading, spacing: 0) {
                header  // "MODEL  / Claude Code"
                Divider().opacity(0.06)
                ForEach(ModelOptions.primaryModels, id:\.alias) { ModelRow(...) }
                DisclosureGroup("More aliases", isExpanded: $moreOpen) {
                    ForEach(ModelOptions.extendedModels, id:\.alias) { ModelRow(...) }
                }
                .tint(.brandPurple)
            }
        }
    }
}
```

`EffortPopoverContent` uses the same `FrostedPopover` shell. Each row checks `effortSupport(for: currentModelLabel)` and applies `.disabled(true)` plus 30%-opacity styling when the level isn't valid.

### 6.6 Injection

```swift
private func pickModel(alias: String) {
    isModelPopoverOpen = false
    PaneTerminalRegistry.shared.view(for: paneId)?.injectText("/model \(alias)")
    PaneTerminalRegistry.shared.view(for: paneId)?.surface?.sendRemoteEnter()
}
```

Same pattern for `pickEffort`. The two-step send (text, then virtual Enter) matches the existing `@memory` injection path at `GhosttyTerminalView.swift:406-408`.

We do **not** locally update `aiModelByPaneId`/`aiEffortByPaneId`. They change only when the next `assistant` message in the JSONL transcript arrives carrying the new value (`message.model` or the parsed effort level). This keeps the footer authoritative — no UI lies if CC fails to apply the switch.

If the user immediately clicks again before transcript catches up, the picker still works (it just highlights the previous alias, since that's what's still in the registry). Fine for v1.

### 6.7 Codex fall-through

When `aiKindByPaneId[paneId] == .codex`:

- The model `Text` is a plain Text with no underline, no Button, no hover (verifiable via `aiKind` switch in `PaneFooterBar`).
- The effort `Text` (when present) same.
- Tooltip on either: `"Click-to-switch is not yet supported for Codex"` (rendered via SwiftUI `.help(_:)`).

The popover content components stay CC-aware via the `aiKind` parameter; if invoked with `.codex` they no-op. That branch is unreachable from the UI but we add it defensively.

### 6.8 Testing

- Unit: `ModelOptionsTests.testEffortSupport_correctlyClassifiesKnownModels` for `Opus 4.7` (full), `Opus 4.6` / `Sonnet 4.6` (noXhigh), `Haiku 4.5` / `nil` / `unknown` (full or none — note: nil → full, see §6.3). Update test expectations alongside.
- Integration: build a fake `PaneTerminalRegistry` that records `injectText` / `sendRemoteEnter` calls. Assert that picking `opus` produces exactly `("/model opus", Enter)`.
- Manual: real CC pane in nusto. Click `Opus 4.7` → pick `sonnet` → command appears + executes → footer updates to `Sonnet 4.6` after CC's next assistant message lands. Pick `xhigh` while in Sonnet → row is disabled (no command sent).
- Manual: real Codex pane → labels are non-clickable (no underline, no popover on click).

---

## 7. Implementation order

Phase 1 is a hard prerequisite for phases 3-5 (they import the shared `FrostedPopover`). After phase 1, phases 2-5 are independent of each other and can ship in any order.

1. **§2.1 FrostedPopover + ExpandAllToggle** (zero-risk new files; no behavioral change yet).
2. **§4 Right-click menu** (smallest scope, replaces existing `menu(for:)`; doesn't depend on §2.1 since `NSMenu` has its own material).
3. **§5 Context popover redesign** (largest UI change; isolated to existing files; touches loading state + ≥80% warning).
4. **§3 Subagents** (new parser events + new store + new badge — bigger surface).
5. **§6 Model/Effort switcher** (CC-only; depends on the existing `PaneTerminalRegistry` plumbing).

Each phase ends with manual smoke per its testing section before merge.

---

## 8. Risks & assumptions

- **Ghostty mouse-reporting binding**: §4.3 assumes there's a way to read the surface's mouse-mode state. If `GhosttyKit` doesn't expose it, we fall back to "always show menu" and miss the TUI-aware behavior. Document the fallback explicitly in the impl PR.
- **Subagent transcript shape**: §3.3 assumes Task tool_use blocks carry `subagent_type`, `description`, and optionally `model` in `input`. This matches Anthropic's documented Task tool input fields, but if a future CC version reshapes those fields the parser silently drops the line. Mitigation: a debug `os_log` + a recovery test once impl starts.
- **Codex CLI flux**: §6.7 punts on Codex switching. Risk: Codex users feel left out. Acceptable for v1; revisit when Codex CLI's slash-command argument behavior is verified.
- **Effort × model classification heuristic** (§6.3) reads the prettified label string. If `prettyModel` output changes (e.g., starts including provider prefixes), `effortSupport` needs to track. A test pins the contract.
- **Skeleton flicker**: §5.3 draws skeleton when the last usage event is >5s old. In practice CC re-streams usage on every assistant turn, so users only see the skeleton at cold start and during long tool waits. If users complain about flicker during normal long-running tools, we widen the threshold to 30s in a follow-up.

---

## 9. References

- Ghostty pane menu screenshot — `/Users/quying/.claude/image-cache/745bad11-bb49-411c-aad1-c1fe91dbc5ad/1.png`
- Subagent status-line reference — `/Users/quying/.claude/image-cache/745bad11-bb49-411c-aad1-c1fe91dbc5ad/2.png`
- CC model and effort docs — `https://code.claude.com/docs/en/model-config`
- Existing Context popover spec — `docs/superpowers/specs/2026-05-04-per-pane-context-popover-design.md`
- Brainstorm session mockups — `.superpowers/brainstorm/55530-1778077014/content/`
