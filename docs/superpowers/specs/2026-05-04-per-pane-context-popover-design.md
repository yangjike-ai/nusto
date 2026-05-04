# Per-pane context popover — design

**Status**: design (brainstorm complete, awaiting user review)
**Date**: 2026-05-04
**Scope**: (1) fix codex sidebar subtitle / pane footer not appearing; (2) remove the global bottom EXPANDBAR + ⌘⇧C shortcut + ForegroundProcessDetector; (3) move context management UI into a per-pane popover anchored at the existing `PaneFooterBar` CTX segment; (4) add a Codex rollout transcript scanner so codex panes get a real CTX bar.
**Out of scope**: keyboard shortcut for the popover, eviction-suggest algorithm for codex panes, History sparkline, VerticalBar, persistence of `ContextInventoryStore` across launches, validation of detection for Gemini / Cursor / Aider / Copilot / Continue.

---

## 1. Decisions log

| Topic | Decision | From options |
| --- | --- | --- |
| Codex detection fix | Walk PTY foreground PID's children one level deep when its basename isn't recognized | direct (only viable mechanism) |
| CTX button form factor | **A** Whole CTX segment becomes a button (chevron + cyan focus ring) | A whole-segment, B separate icon, C chip-only |
| Popover form | **A** SwiftUI popover anchored above the CTX segment | A popover, B inline drawer, C sheet |
| Popover content | **C** Categories + Evict only (no VerticalBar, no Sparkline) | A all 4 blocks, B drop VerticalBar, C minimal |
| ⌘⇧C shortcut | **B** Removed entirely | A remap, B remove, C scoped |
| Codex pane scope | **D** Implement Codex rollout scanner now; hide Evict for codex panes | A 0%-render, B hide CTX, C hide footer, D add scanner |
| Deletion list | All 9 files (4 drawer + 4 expanded + 1 detector) + ContentView/Shortcuts cleanup | confirmed during scoping |

---

## 2. Bug fix · Codex sidebar subtitle / pane footer

### 2.1 Root cause

`PaneAIPoller.resolve(pids:)` derives a pane's AI flavor from the basename of its PTY foreground PID's executable (`proc_pidpath`). Codex installed via npm (`/opt/homebrew/bin/codex`) is a `#!/usr/bin/env node` shim that `spawn`s the actual Rust binary at `…/vendor/<triple>/codex/codex` with `stdio: "inherit"` and *without* setting a new process group. The PTY's foreground process group leader stays `node`, so the basename is `node`, and `AIKind.detect("node")` returns `nil` — the registry never gets a codex entry, and both the sidebar `AISubtitleRow` and `PaneFooterBar` decline to render.

Claude (`claude` is a single native binary) is unaffected.

### 2.2 Fix

`PaneAIPoller.resolve(pids:)`:

```swift
for (paneId, pid) in pids {
    let topName = ProcUtils.processName(pid: pid)
    if let kind = AIKind.detect(executable: topName) {
        kinds[paneId] = kind
        if let cwd = ProcUtils.processCwd(pid: pid) { cwds[paneId] = cwd }
        continue
    }
    // Wrapper case (node/bun/python/...): walk one level of children.
    for childPID in ProcUtils.childPIDs(of: pid) {
        let childName = ProcUtils.processName(pid: childPID)
        if let kind = AIKind.detect(executable: childName) {
            kinds[paneId] = kind
            if let cwd = ProcUtils.processCwd(pid: childPID) { cwds[paneId] = cwd }
            break
        }
    }
}
```

**Why depth = 1 only.** A second level only matters for user-written wrapper scripts (`run-codex.sh` invoking `node` invoking `codex`). Those aren't a 1.0 concern. Going deeper risks misattributing a grandchild's process (e.g., a claude session launched by a codex tool call) as the pane's AI flavor.

**Why use the child's cwd, not the wrapper's.** The wrapper (`node`) is started in the user's shell cwd; the actual AI process inherits or `chdir`s to the project cwd. The child's cwd is more useful for the rollout-matching logic in §4.

### 2.3 New helper · `ProcUtils.childPIDs(of:)`

```swift
static func childPIDs(of pid: Int32) -> [Int32] {
    var count = proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(pid), nil, 0)
    guard count > 0 else { return [] }
    var buf = [Int32](repeating: 0, count: Int(count) / MemoryLayout<Int32>.stride)
    count = buf.withUnsafeMutableBufferPointer { ptr in
        proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(pid),
                      ptr.baseAddress, Int32(buf.count) * Int32(MemoryLayout<Int32>.stride))
    }
    let n = max(0, Int(count) / MemoryLayout<Int32>.stride)
    return Array(buf.prefix(n)).filter { $0 > 0 }
}
```

`PROC_PPID_ONLY` is documented in `<libproc.h>`. Alternative if it returns 0 on a future macOS: fall back to a sysctl process-table walk filtered by `e_ppid == pid` (we already know the technique — `ForegroundProcessDetector.liveSysctlSnapshot` does it).

### 2.4 Files touched

| File | Change |
| --- | --- |
| `Sources/Sidebar/PaneAIPoller.swift` | `resolve(pids:)` body replaced with the 2-step lookup |
| `Sources/Terminal/ProcUtils.swift` | Add `childPIDs(of:)` helper |

---

## 3. Removals · Global drawer + ⌘⇧C

### 3.1 Whole files deleted (9)

| File | Reason |
| --- | --- |
| `Sources/Drawer/BottomDrawerShell.swift` | Container for the global drawer; per-pane popover replaces it |
| `Sources/Drawer/DrawerCollapsedStrip.swift` | The EXPANDBAR strip itself |
| `Sources/Drawer/DrawerVisibility.swift` | State driving EXPANDBAR open/close |
| `Sources/Drawer/DrawerExpanded/ExpandedDrawerView.swift` | Old expanded drawer container |
| `Sources/Drawer/DrawerExpanded/VerticalBar.swift` | Per-pane CTX bar in footer makes this redundant |
| `Sources/Drawer/DrawerExpanded/HistorySparkline.swift` | Sparkline cut by Q3=C choice |
| `Sources/Drawer/DrawerExpanded/InventoryRow.swift` | Only used by HistorySparkline branch |
| `Sources/Context/Detection/ForegroundProcessDetector.swift` | Process-wide AI scanner; only consumer was DrawerVisibility |
| `Sources/Context/Detection/` (directory) | Empty after the file above is removed |

The `Sources/Drawer/` directory is empty after deletes and is removed.

### 3.2 Whole files moved (2)

| Old path | New path |
| --- | --- |
| `Sources/Drawer/DrawerExpanded/CategoryList.swift` | `Sources/Pane/ContextPopover/CategoryList.swift` |
| `Sources/Drawer/DrawerExpanded/EvictSuggestPanel.swift` | `Sources/Pane/ContextPopover/EvictSuggestPanel.swift` |

Internal contents of these two files are touched only minimally (see §4 for `CategoryList` — it gets the "render only categories with non-zero data" change).

### 3.3 `ContentView.swift` deletions

Lines / blocks removed:

- `@StateObject private var drawerVisibility = DrawerVisibility()`
- `@StateObject private var fgDetector = ForegroundProcessDetector()`
- `@State private var focusedAIKind: AICliKind = .none`
- `@State private var fgTimer: Timer?`
- The `BottomDrawerShell(visibility: …, store: …, sourceLabel: …, reduceMotion: …)` mount block inside `workspaceArea`
- `startForegroundDetection()` / `stopForegroundDetection()` methods
- `focusedSourceLabel` computed property
- `.onChange(of: focusedAIKind) { kind in drawerVisibility.update(focusedKind: kind) }` line
- `.onAppear { startForegroundDetection() }` and `.onDisappear { stopForegroundDetection() }`
- The big comment block above `focusedPaneId` referring to the process-wide detector

No imports change; ContentView only imports `SwiftUI`.

### 3.4 Shortcut wiring deletions

| File | Deletion |
| --- | --- |
| `Sources/Shortcuts/ShortcutDefinitions.swift` | `case toggleContextDrawer` from the enum + the `.init(key:"c", modifiers:[.command,.shift], action:.toggleContextDrawer)` default-binding entry |
| `Sources/Shortcuts/ShortcutHandler.swift` | The `static let nustoToggleContextDrawer` Notification.Name + the `case .toggleContextDrawer:` arm |
| `Sources/Shortcuts/ShortcutPersistence.swift` | The `.toggleContextDrawer` ↔ `"toggleContextDrawer"` string-map entries (both directions) |

### 3.5 Xcode project regeneration

`project.yml` resolves Sources by directory walk, so file removes / adds re-flow on the next `xcodegen generate`. The implementation plan must include a `xcodegen` step before building.

---

## 4. Per-pane CTX popover

### 4.1 CTX button affordance (`FooterRow.contextSegment`)

The CTX segment lives inside `FooterRow` (the private struct in `PaneFooterBar.swift`), which already has `kind: AIKind` and `store: ContextInventoryStore`. Add to `FooterRow`:

```swift
@State private var isCtxPopoverOpen = false
@State private var ctxHovered = false
```

Current layout:
```
CTX  ▓▓▓▓░  41%
```
Becomes:
```
[ CTX  ▓▓▓▓░  41%  ▾ ]
```

Concrete changes inside `contextSegment`:

- Append a 9px chevron `Text(isCtxPopoverOpen ? "▴" : "▾")` (Palette.cyan) at the end of the existing HStack.
- Wrap the whole HStack with `.padding(.horizontal, 4).padding(.vertical, 2)`, plus a background overlay:
  - default: `Color.clear`
  - hover: `Palette.cyan.opacity(0.06)` + 1px `Palette.cyan.opacity(0.25)` outline (RoundedRectangle cornerRadius 3)
  - popover open: `Palette.cyan.opacity(0.10)` + full-strength `Palette.cyan` outline
- `.contentShape(Rectangle()).onHover { ctxHovered = $0 }.onTapGesture { isCtxPopoverOpen.toggle() }`
- `.popover(isPresented: $isCtxPopoverOpen, attachmentAnchor: .rect(.bounds), arrowEdge: .top) { ContextPopoverContent(store: store, kind: kind).frame(width: 340) }`. `arrowEdge: .top` requests the arrow on the top edge of the CTX button, placing the popover above; SwiftUI auto-flips when there's no vertical room above (small pane at top of window).

### 4.2 Popover modifier (combined with §4.1's tap state)

```swift
.popover(isPresented: $isCtxPopoverOpen,
         attachmentAnchor: .rect(.bounds),
         arrowEdge: .top) {
    ContextPopoverContent(store: store, kind: kind)
        .frame(width: 340)
}
```

SwiftUI handles ESC dismiss, focus, and click-outside dismiss. macOS popovers honour `arrowEdge`'s placement preference and auto-flip if there's no room.

### 4.3 New view · `ContextPopoverContent`

`Sources/Pane/ContextPopover/ContextPopoverContent.swift`:

```swift
struct ContextPopoverContent: View {
    @ObservedObject var store: ContextInventoryStore
    let kind: AIKind

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            CategoryList(store: store)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

            // Evict panel: claude only. Codex has no per-item tracking.
            if kind == .claudeCode {
                Divider()
                EvictSuggestPanel(store: store, onApplyHint: { })
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            }
        }
        .background(
            ZStack {
                Color(red: 8/255, green: 8/255, blue: 14/255).opacity(0.95)
                ScanLinesBackground(opacity: 0.014).allowsHitTesting(false)
            }
        )
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.cyan).frame(height: 1)
        }
    }

    private var header: some View {
        HStack {
            Text("◢◤ CONTEXT · \(store.totalTokens / 1000)k / \(store.contextWindowMax / 1000)k")
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.cyan)
                .tracking(LetterSpacing.sectionLabel)
            Spacer()
            Text("ESC")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
    }
}
```

The `onApplyHint: { }` no-op is preserved from the old call site; eviction-apply is itself out of scope for this PR.

### 4.4 `CategoryList` adapter

`CategoryList` already iterates `ContextCategory.allCases` and skips any category with `store.tokens(in: cat) == 0` (the existing `if total > 0` guard at the top of the inner ForEach). No code change needed — the file just moves. Outcome:

- claude pane → renders rows for whichever of `system / memory / files / turns / toolResults` have data
- codex pane → renders `codexInputFresh` / `codexInputCached` rows (the two new cases added in §5.5; claude panes never populate these so they auto-hide)

No `if kind == ...` branching inside `CategoryList`; the data drives the rendering.

### 4.5 Footer-codex-pane behavior

`PaneFooterBar` already renders for any pane where `aiRegistry.aiKindByPaneId[paneId]` is set. After §2 the bug is fixed and codex panes hit this path. No additional code needed in `PaneFooterBar` to "enable" codex — it just works. The Evict-hidden-for-codex behavior lives entirely in `ContextPopoverContent` (§4.3 above).

### 4.6 Files touched

| File | Change |
| --- | --- |
| `Sources/Pane/PaneFooterBar.swift` | CTX segment becomes a button + popover modifier + state |
| `Sources/Pane/ContextPopover/ContextPopoverContent.swift` | **New** |
| `Sources/Pane/ContextPopover/CategoryList.swift` | **Moved** + render-only-present-categories change |
| `Sources/Pane/ContextPopover/EvictSuggestPanel.swift` | **Moved** (no content change) |

---

## 5. Codex transcript scanner

### 5.1 New file · `Sources/Context/Streaming/CodexRolloutScanner.swift`

Mirrors `ClaudeTranscriptScanner` shape:

- Watches `~/.codex/sessions/` recursively via `FSEventStream` (`kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes`)
- Per-file resume offset map `[URL: UInt64]` so we don't re-parse seen content
- `bootstrapExistingFiles()` tail-scans the most-recently-modified 8 rollout files (last 12 lines each) at startup
- Parses `rollout-*.jsonl` only

### 5.2 Schema interpretation

For each line in a rollout file:

```jsonc
// Line 1: session metadata
{"type":"session_meta","payload":{"cwd":"/Users/…/project","cli_version":"0.128.0-…",…}}

// Periodic during turn:
{"type":"turn_context","payload":{"cwd":"/…","model":"gpt-5.5",…}}

// After each model response:
{"type":"event_msg","payload":{
   "type":"token_count",
   "info":{
     "last_token_usage":{"input_tokens":123811,"cached_input_tokens":60288,"output_tokens":2477,"reasoning_output_tokens":1640,"total_tokens":126288},
     "total_token_usage":{…},
     "model_context_window":258400
   },
   "rate_limits":{…}
}}
```

The scanner extracts:

| Source | Used for |
| --- | --- |
| `session_meta.payload.cwd` | Initial cwd for the file (fallback) |
| `turn_context.payload.cwd` | Updates the file's most-recent cwd (in case it changes; today it doesn't) |
| `turn_context.payload.model` | Pushed to `PaneAIRegistry.setModel(_, for:)` for matching panes |
| `event_msg.payload.type=="token_count"` → `info.last_token_usage.input_tokens` | Current context fill (totalTokens) |
| `event_msg…info.last_token_usage.cached_input_tokens` | The "cached" category breakdown |
| `event_msg…info.model_context_window` | `ContextInventoryStore.contextWindowMax` for codex panes |

Lines without `info` (the early `token_count` events have `"info": null`) are skipped silently — they're fine for the rate-limits-only path used by `CodexUsageReader`, but irrelevant here.

### 5.3 Pane matching

Per-file state:

```swift
private struct FileState {
    var resumeOffset: UInt64 = 0
    var currentCwd: String?
}
private var fileStates: [URL: FileState] = [:]
```

When a `session_meta` or `turn_context` line is seen, update `fileStates[url].currentCwd`. When a `token_count` line is seen, compute matching panes:

```swift
let cwd = fileStates[url]?.currentCwd ?? sessionMetaCwd
let panes = registry.aiCwdByPaneId.compactMap { (paneId, paneCwd) in
    paneCwd == cwd ? paneId : nil
}
for paneId in panes {
    storeProvider(paneId).ingestCodexUsage(
        input: lastTokenUsage.inputTokens,
        cached: lastTokenUsage.cachedInputTokens,
        contextWindow: info.modelContextWindow
    )
    if let model = currentModel {
        registry.setModel(model, for: paneId)
    }
}
```

Multiple codex panes sharing the same cwd both get updated — same behavior as the claude scanner.

### 5.4 `ContextInventoryStore` extensions

Two changes inside `Sources/Context/State/ContextInventoryStore.swift`:

1. `contextWindowMax` becomes `private(set) var` (was `let`).
2. New method that mirrors the `case .system` pathway in `ingest(_:)` — replace the codex category items in `allItems` rather than adding to a separate map (the store's source of truth is `allItems`; categories are derived via `tokens(in:)`):

```swift
func ingestCodexUsage(input: Int, cached: Int, contextWindow: Int) {
    if contextWindowMax != contextWindow { contextWindowMax = contextWindow }
    totalTokens = input
    cachedTokens = cached

    // Replace any existing codex items.
    allItems.removeAll { $0.category == .codexInputFresh || $0.category == .codexInputCached }
    let fresh = max(0, input - cached)
    if fresh > 0 {
        allItems.append(ContextItem(
            category: .codexInputFresh,
            displayName: "Input · fresh",
            tokenCount: fresh
        ))
    }
    if cached > 0 {
        allItems.append(ContextItem(
            category: .codexInputCached,
            displayName: "Input · cached",
            tokenCount: cached,
            cachedTokenCount: cached
        ))
    }

    // Don't touch currentTurn — codex rollouts don't have a clean turn index.
    historyRecorder.record(store: self)
}
```

Public API of the store (`fillPercent`, `totalTokens`, `currentTurn`, `tokens(in:)`, `items(in:)`) stays unchanged. `CategoryList` reads via `tokens(in:)`; `EvictSuggestPanel` filters `allItems` by `.files` and naturally produces "no items to evict" for codex panes (the popover hides the panel anyway via §4.3, so the user never sees that empty state).

### 5.5 `ContextCategory` extension

`Sources/Context/State/ContextCategory.swift` currently has cases `system, memory, files, turns, toolResults`. Add 2 cases (preserve existing case ordering for `Codable` stability):

```swift
enum ContextCategory: String, CaseIterable, Codable {
    case system, memory, files, turns, toolResults
    case codexInputFresh
    case codexInputCached

    var label: String {
        switch self {
        // existing arms unchanged
        case .codexInputFresh: "Input · fresh"
        case .codexInputCached: "Input · cached"
        }
    }

    var color: Color {
        switch self {
        // existing arms unchanged
        case .codexInputFresh: Palette.blueCodex
        case .codexInputCached: Palette.cyan.opacity(0.65)
        }
    }
}
```

Color choice: `blueCodex` for fresh (codex brand-blue, parallel to `.files` which also uses `blueCodex`); cached gets a softer cyan to read as "this part is already paid-for cache".

### 5.6 AppModel wiring

`Sources/App/AppModel.swift`:

```swift
private(set) var codexRolloutScanner: CodexRolloutScanner!

// after claudeTranscriptScanner.start():
self.codexRolloutScanner = CodexRolloutScanner(
    storeProvider: { [weak self] paneId in
        self?.contextStore(for: paneId) ?? ContextInventoryStore()
    }
)
codexRolloutScanner.start()
```

If `~/.codex/sessions/` doesn't exist (user has never run codex), the scanner sits idle exactly like the claude scanner does for first-time users.

### 5.7 Files touched

| File | Change |
| --- | --- |
| `Sources/Context/Streaming/CodexRolloutScanner.swift` | **New** |
| `Sources/Context/State/ContextInventoryStore.swift` | `contextWindowMax` mutable, add `ingestCodexUsage` |
| `Sources/Context/State/ContextCategory.swift` | Add 2 cases + display/color extensions |
| `Sources/App/AppModel.swift` | Instantiate + start the scanner |

---

## 6. Validation steps

After the implementation lands, run these 5 checks against a fresh launch:

1. Empty workspace, no AI started → no footer, no subtitle, no popover affordance anywhere.
2. Start `claude` in pane #1 → sidebar shows `*` subtitle, pane #1 gets footer, CTX bar fills as the first assistant turn lands.
3. Start `codex` (npm-installed) in pane #2 → sidebar shows codex glyph subtitle, pane #2 gets footer, CTX bar fills after the first `token_count` event.
4. Click the CTX button in the codex pane → popover opens above the button. Categories shows `Input · fresh` / `Input · cached`. Evict panel **absent**. ESC closes.
5. Click the CTX button in the claude pane → popover shows whichever of `system / memory / files / turns / toolResults` have non-zero data. Evict panel **present** (shows top file candidate or "No items to evict" while context is small).

Smoke checks:
- Resize the window so the popover would clip the top — SwiftUI auto-flips it to below the button (no manual handling needed).
- Open popover, click on a different pane → focus moves; the open popover dismisses (SwiftUI behavior).
- Run `xcodegen generate` after deletions — build succeeds with no orphan `import` errors.

---

## 7. Risks

1. **`proc_listpids(PROC_PPID_ONLY, …)` returning short on some macOS builds.** Fallback: a sysctl-based child enumeration in `ProcUtils` (port the relevant block from the about-to-be-deleted `ForegroundProcessDetector`). If we hit this in QA, do the port; otherwise keep the lighter `proc_listpids` path.

2. **Codex rollout `turn_context.cwd` semantics.** Codex 0.128 doesn't support runtime cd, so `session_meta.cwd` is sufficient; `turn_context.cwd` is treated as authoritative (and identical) for forward compat. If a future codex changes this, the scanner already prefers the most recently observed `turn_context.cwd`.

3. **`ContextInventoryStore.contextWindowMax` becoming mutable.** Only writers are the two scanners; readers all use the property as before. Risk = a future caller mistakenly mutates it from outside the scanner. Mitigation: keep the property `private(set)`; the only public write surfaces are `ingestCodexUsage(…, contextWindow:)` (codex) and a new `setContextWindow(_:)` wrapper if we end up wanting Claude to vary as well. For this PR the Claude scanner doesn't need to set it (Claude default 200k stays correct).

4. **Multiple codex panes sharing the same cwd.** Both stores update from the same rollout — over-counting could appear if one pane is stale. Same trade-off as the claude scanner. Cosmetic, not data integrity. Documented; not fixed in this PR.

5. **xcodeproj merge conflicts.** Removing 9 files and adding 4 will produce a noisy `pbxproj` diff. Run `xcodegen generate` once at the end of implementation; commit the regenerated `pbxproj` as the last step before the validation pass.

---

## 8. Files touched (consolidated)

| File | Action |
| --- | --- |
| `Sources/Sidebar/PaneAIPoller.swift` | edit |
| `Sources/Terminal/ProcUtils.swift` | edit |
| `Sources/Pane/PaneFooterBar.swift` | edit |
| `Sources/Pane/ContextPopover/ContextPopoverContent.swift` | new |
| `Sources/Pane/ContextPopover/CategoryList.swift` | move (+ small edit) |
| `Sources/Pane/ContextPopover/EvictSuggestPanel.swift` | move |
| `Sources/Context/Streaming/CodexRolloutScanner.swift` | new |
| `Sources/Context/State/ContextInventoryStore.swift` | edit |
| `Sources/Context/State/ContextCategory.swift` | edit |
| `Sources/App/AppModel.swift` | edit |
| `Sources/App/ContentView.swift` | edit (deletes) |
| `Sources/Drawer/BottomDrawerShell.swift` | delete |
| `Sources/Drawer/DrawerCollapsedStrip.swift` | delete |
| `Sources/Drawer/DrawerVisibility.swift` | delete |
| `Sources/Drawer/DrawerExpanded/ExpandedDrawerView.swift` | delete |
| `Sources/Drawer/DrawerExpanded/VerticalBar.swift` | delete |
| `Sources/Drawer/DrawerExpanded/HistorySparkline.swift` | delete |
| `Sources/Drawer/DrawerExpanded/InventoryRow.swift` | delete |
| `Sources/Context/Detection/ForegroundProcessDetector.swift` | delete |
| `Sources/Shortcuts/ShortcutDefinitions.swift` | edit (deletes) |
| `Sources/Shortcuts/ShortcutHandler.swift` | edit (deletes) |
| `Sources/Shortcuts/ShortcutPersistence.swift` | edit (deletes) |
| `nusto.xcodeproj/project.pbxproj` | regenerate via `xcodegen` |
