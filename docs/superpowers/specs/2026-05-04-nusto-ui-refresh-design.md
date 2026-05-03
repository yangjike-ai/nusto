# Nusto UI refresh — design

**Status**: design (brainstorm complete, awaiting user review)
**Date**: 2026-05-04
**Scope**: cross-cutting UI/UX refresh of the running nusto app — Memory Atlas, Settings, sidebar transition, quota bar, spaces subtitle list, plus a Codex parser bug discovered during scoping.
**Out of scope**: any backend / multiplexer / Ghostty integration changes; new features beyond what's listed.

---

## 1. Decisions log

| Topic | Decision | From options |
| --- | --- | --- |
| App display name | `Nusto` (capital N) | direct request |
| Sidebar pinned↔floating | **B** Apple-grade transition with main-content coordination | A simple, B animation, C halfway |
| Settings panel style | **A** card-based (`SettingsRowCard` everywhere) | A cards, B grouped list, C bare sections |
| Spaces subtitle scope | **a1+b1** AI terminals only · all tabs always expanded | a1/a2 × b1/b2/b3 |
| Subtitle row visual | A3 chip + brand glyph + V2 muted brand color + P1 chip-corner red dot + G1 `>_` glyph for Codex + T3 (55% alpha) gradient for Codex chip | A1–A4 then V1/V2/V3 then P1/P2/P3 then G1–G4 then T1/T2/T3 |
| Atlas line states | three states; default **10%**, search-miss **3%**, selected adjacent **75% cyan** | A1 6% / **A2 10%** / A3 14% |
| Atlas selected label | 11px sans-serif `#dadcdf`, no bg, 8px below node, trailing ellipsis | direct match to user reference |
| Quota popover | remove; replace with `.help()` tooltip + gear button | direct request |
| Codex parser | fix to read current schema (`payload.rate_limits.{primary, secondary}`) | bug discovered during scoping |

---

## 2. Memory Atlas

### 2.1 Three-state edge rendering

Today (`Sources/Atlas/UI/EdgeRenderer.swift`) edges have two states (highlight/dim) layered over a base opacity. The state machine collapses "no selection" and "selection but not adjacent" together — both render at base opacity. We need three distinct states.

**New behavior**:

| State | Trigger | Explicit edge α | Similarity edge α | Color |
| --- | --- | --- | --- | --- |
| `selected` | endpoint ∈ `highlightAdjacentTo` | 0.75 | 0.40 | `Palette.cyan` |
| `default` | none of the above | 0.10 | 0.055 | `Palette.foreground` |
| `miss` | endpoint ∈ `dimmedNodeIds` | 0.03 | 0.02 | `Palette.foreground` |

**State precedence** (top wins): `miss` > `selected` > `default`. `miss` wins because a search-filtered node should disappear from view even if it would otherwise be adjacent to the selected node.

**Width / dash unchanged**: explicit `lineWidth 0.6` no dash; similarity `lineWidth 0.4` dashed `[2.5, 3]`. Selected state uses `lineWidth 0.9` (slight bump to keep readable at 75% cyan).

**Behavior change** (intent-level): when a node is selected, non-adjacent edges no longer dim to `0.045`. They drop to `default` (`0.10`). The selected highlight is now additive (it pops by going up to `0.75`), not subtractive (everything else doesn't crash to near-zero). User said "三种状态" exactly — this is the only interpretation consistent with that.

### 2.2 Selected node label

Today the selected node's name appears only in the right detail panel. Add an inline label below the node on the canvas.

**Spec**:
- Position: 8px below the node circle, centered horizontally on the node center.
- Typography: 11px sans-serif (system font), color `#dadcdf` (Palette `subtleText`-adjacent but slightly brighter for legibility on dark canvas).
- No background, no border, no halo.
- Truncation: trailing ellipsis when label width exceeds 180px. Hover (existing detail panel) still shows the full name.
- Only rendered when `selectedNodeId != nil` AND that node is in the visible (non-dimmed) set. If the user filters the selected node out via search, label disappears (the node circle is already invisible/dim).

**Implementation note**: render as a SwiftUI `Text` overlay positioned via the same `positions` dictionary used by `EdgeRenderer`, *not* inside the Canvas — keeping it in the SwiftUI view tree gives proper ellipsis + hit-testing.

### 2.3 Files touched

| File | Change |
| --- | --- |
| `Sources/Atlas/UI/EdgeRenderer.swift` | Replace alpha computation with the 3-state precedence table |
| `Sources/Atlas/UI/AtlasGraphView.swift` | Add the selected-node label overlay layer |
| `Sources/Atlas/UI/NodeView.swift` | Untouched (selected ring stays as-is) |
| `Sources/Atlas/UI/AtlasFilterState.swift` | Untouched (already produces `dimmedNodeIds`) |

---

## 3. Settings — unified card style

### 3.1 Pattern

All seven panes use one rule:

```
SettingsPaneShell (title)
└── Section (label: small uppercase, tracking 0.18em, Palette.subtleText)
    └── SettingsRowCard (white.opacity(0.025) bg, rounded 6, 12px padding)
        ├── horizontal: row-label (uppercase) | row-control (right-aligned)
        └── stacked: row-label, row-control, optional help-text, optional button-row
```

`Section` is a new tiny helper (just a labeled VStack — no extra background). Card→card gap: 6px. Section→section gap: 18px.

### 3.2 Per-pane changes

| Pane | Current | Change |
| --- | --- | --- |
| General | already uses `SettingsRowCard` | confirm spacing matches new section rule; no logic change |
| Appearance | `Form` `.grouped` style | rewrite as `SettingsPaneShell` + `Section`s + `SettingsRowCard` rows; existing Toggle/Slider bindings preserved verbatim |
| Terminal | `JSONEditorCard` only | wrap in section "Ghostty Config"; **move Save / Reset buttons to top-right of the row-card** (not bottom); preserve existing save logic |
| Shortcuts | (currently consistent — verify) | confirm pattern; no logic change |
| Atlas | (currently uses cards — verify) | confirm pattern; no logic change |
| Quota | (currently uses cards — verify) | confirm pattern; no logic change |
| About | already uses cards | update hardcoded `"nusto v…"` string to `"Nusto v…"` |

### 3.3 `JSONEditorCard` restructure (Save/Reset top-right)

Today: label at top, then `TextEditor`, then error text, then a bottom HStack with `Save` / `Reset to defaults` / placeholder text. User wants Save/Reset visually at top-right of the card — at the same vertical level as the label.

New layout:
```
┌── label (left) ─── (spacer) ─── [Reset] [Save] ──┐
│                                                  │
│  TextEditor                                      │
│                                                  │
│  error text (if any, red)                        │
│  placeholder hint (subtleText)                   │
└──────────────────────────────────────────────────┘
```

Buttons stay borderless cyan as today. Tab order: `TextEditor → Reset → Save`.

### 3.4 Files touched

| File | Change |
| --- | --- |
| `Sources/Settings/UI/SettingsPaneShell.swift` | Add a `SettingsSection` helper; restructure `JSONEditorCard` (move buttons to header) |
| `Sources/Settings/UI/AppearancePane.swift` | Rewrite from `Form` to `SettingsPaneShell`+rows |
| `Sources/Settings/UI/TerminalSettingsPane.swift` | Wrap content in a `SettingsSection("Ghostty Config")`; new card layout flows from `JSONEditorCard` change |
| `Sources/Settings/UI/AboutPane.swift` | Update format string (rename) |
| `Sources/Settings/UI/{General,Shortcuts,Atlas,Quota}Pane.swift` | Audit + bring section spacing in line with the new rule (small touches expected) |

---

## 4. App rename: nusto → Nusto

User-visible occurrences only — the Xcode project name `nusto.xcodeproj`, the Swift module `nusto`, the bundle identifier `com.nusto.app`, the build product directory, and all internal symbols/comments stay lowercase.

| File | Change |
| --- | --- |
| `project.yml` | Add `INFOPLIST_KEY_CFBundleDisplayName: Nusto`. `PRODUCT_NAME: nusto` stays (controls binary name). |
| `Sources/Window/MainWindowController.swift:47` | `window.title = "Nusto"` |
| `Sources/App/AppDelegate.swift:64` | `panel.title = "Nusto"` |
| `Sources/Settings/UI/AboutPane.swift:26` | format string prefix `"Nusto v…"` |

After change: macOS menu bar shows "Nusto", Dock label shows "Nusto", window title shows "Nusto", Settings → About shows "Nusto v…".

Verify by `xcodegen` regen + build + visual check on every surface above.

---

## 5. Sidebar pinned ↔ floating transition

### 5.1 Current state

`SidebarController.targetWidth` is `240` when pinned and `0` when floating; the sidebar visual is a fixed-240 frame that lives either inside the layout (pinned) or as an overlay (floating). When `togglePin()` fires, `targetWidth` flips instantly and the visual snaps from inset+rounded+shadowed to flush+square. That's the "shake" the user reported.

### 5.2 New behavior — coordinated transition

**Animation envelope**: 250ms, `.easeInOut`, *driven by a single state change* so the layout reflow and the visual morph stay perfectly in sync.

**Pinned → floating** (un-pin):
1. `targetWidth: 240 → 0` over 250ms (main content slides left, claiming the freed width).
2. Sidebar visual frame shifts from `verticalInset 0 → 8`, simultaneously over 250ms.
3. Trailing corner radius `0 → 14` interpolated.
4. Drop shadow fade-in: `radius 0 → 22`, `opacity 0 → 0.5`.
5. Background opacity `bgController.sidebarOpacity * 0.65 → 0.96` interpolated.
6. After animation: sidebar is fully overlay; if cursor was over the sidebar, hover state stays expanded; if cursor was elsewhere, sidebar collapses (with the existing 140ms hover-exit path).

**Floating → pinned** (pin):
- Reverse the above. Width animates 0→240, visual interpolates back to flush.
- During the animation the overlay is still rendered, so the user sees a single morphing panel — not a panel disappearing followed by a layout reflow.

### 5.3 Implementation notes

- All five animatable properties (`targetWidth`, `verticalInset`, `cornerRadius`, `shadowRadius`, `bgOpacity`) need to be expressed as continuous values driven by `isPinned` so SwiftUI's animation system can interpolate them. Today some are `if`-branched (e.g. shadow `if isOverlay`), which yields step-changes. Refactor to a single `interpolation: Double` (1.0 = pinned, 0.0 = floating) and interpolate every property from it.
- `withAnimation(.easeInOut(duration: 0.25))` wrapping the `togglePin()` body is the entry point. If `Settings.appearance.reduceMotion` is true, set duration to 0.
- The overlay-only hover-flow (existing 150/140ms expand/collapse on cursor) is unchanged — that's a different state (`state` enum) than `isPinned`. Don't mix the two animation envelopes.

### 5.4 Files touched

| File | Change |
| --- | --- |
| `Sources/Sidebar/SidebarShell.swift` | Replace `if isOverlay` step-changes with interpolated values driven by `interpolation` Double |
| `Sources/Sidebar/SidebarController.swift` | `togglePin()` wraps state mutation in `withAnimation(.easeInOut(duration: motion ? 0.25 : 0))` |

---

## 6. Quota bar redesign

### 6.1 UI changes (no data change)

- Remove the `.popover()` modifier and `QuotaPopover` view from `QuotaBarView`. Users get info via the existing `.help()` tooltip (system NSHelpManager — passive, not a custom view). `QuotaPopover.swift` can be deleted.
- Add a gear button at the trailing edge of the bar:
  - 22 × 22 hit target, gear SF symbol or hand-drawn 13px gear icon, color `#8c8f95` default, `#dadcdf` on hover with `rgba(255,255,255,0.06)` background.
  - On click: `NSApp.sendAction("showSettingsWindow:" …)` — same as the existing tap-to-open-settings on the text label, but now an explicit visual affordance.
- Keep the text label's tap → settings behavior. Two entry points (text + gear) is fine; tooltip differentiates ("Open Settings → Quota" on text, "Open Settings" on gear).
- Frame stays `360 × 24`. Layout: text left-padded 16, then `Spacer`, then gear, with 6px right padding.

### 6.2 Codex parser fix (`Sources/Quota/CodexUsage.swift`)

**Bug**: parser looks for top-level `obj["type"] == "token_count"` and `obj["limits"]: [[String: Any]]`. Real schema is:

```json
{
  "type": "event_msg",
  "payload": {
    "type": "token_count",
    "rate_limits": {
      "primary":   { "used_percent": 2.0,  "window_minutes": 300,   "resets_at": 1777836041 },
      "secondary": { "used_percent": 16.0, "window_minutes": 10080, "resets_at": 1778243860 },
      "limit_id": "codex", "plan_type": "pro", ...
    }
  }
}
```

**Fix in `parseLatest`**:
1. Read `obj["payload"] as? [String: Any]` — that's where the new schema puts `type` and `rate_limits`.
2. Match on `payload.type == "token_count"`.
3. Read `payload.rate_limits` as a dict, iterate its keys, treat each `[String: Any]` value as a window. Skip metadata keys: `limit_id`, `limit_name`, `credits`, `plan_type`, `rate_limit_reached_type` (anything that isn't itself a dict with `used_percent`).
4. Map each window:
   - `key`: the dict key (e.g. `"primary"`, `"secondary"`)
   - `label`: derive from `window_minutes` (300 → `"5h"`, 10080 → `"weekly"`, otherwise `"\(min/60)h"`); the dict has no `label` field today
   - `usedPercentage`: `used_percent`
   - `leftPercentage`: `100 - used_percent`
   - `windowMinutes`: `window_minutes`
   - `resetsAt`: epoch-seconds Double (current code parses ISO8601; real format is epoch number — change to `Date(timeIntervalSince1970:)`)

### 6.3 Layout key change (`Sources/Quota/QuotaResponsiveLayout.swift`)

Currently `formatCompact` looks up windows by `key.contains("5h")` / `key.contains("week")`. With the fix above, real keys will be `"primary"` / `"secondary"`. Switch to `windowMinutes`-based lookup:

```swift
let fh = cx.windows.first(where: { $0.windowMinutes == 300 })?.roundedUsedPercentage
let sd = cx.windows.first(where: { $0.windowMinutes == 10080 })?.roundedUsedPercentage
```

Apply to both `formatCompact` and `formatFull`.

### 6.4 Files touched

| File | Change |
| --- | --- |
| `Sources/Quota/UI/QuotaBarView.swift` | Drop popover, add gear button trailing |
| `Sources/Quota/UI/QuotaPopover.swift` | Delete |
| `Sources/Quota/CodexUsage.swift` | Parser rewrite per §6.2 |
| `Sources/Quota/QuotaResponsiveLayout.swift` | Window lookup by `windowMinutes` |

---

## 7. Spaces subtitle list

### 7.1 Data model

A new enum identifies the AI flavor of a terminal:

```swift
enum AIKind: String, Codable {
    case claudeCode, codex, gemini, cursorAgent, aider, ghCopilot, continueDev, unknown
}
```

The detection runs once when a `TerminalProcess` is created, by matching the executable basename:

| Basename match | `AIKind` |
| --- | --- |
| `claude`, `claude-code` | `.claudeCode` |
| `codex` | `.codex` |
| `gemini` | `.gemini` |
| `cursor-agent`, `cursor` | `.cursorAgent` |
| `aider` | `.aider` |
| `gh-copilot`, `copilot` | `.ghCopilot` |
| `continue` | `.continueDev` |
| anything else | `nil` (plain terminal) |

`TerminalProcess` gains `var aiKind: AIKind?`. `Pane` gains a computed `aiKind` that returns `process.aiKind` for `.terminal` panes, `nil` otherwise. **Plain terminals have `aiKind == nil`** and are excluded from the subtitle list (per user: a1).

### 7.2 Subtitle row visuals

```
┌───── tab name (existing) ────────────────────┐
│ [chip] /Users/qu…/work/gitlab/nusto    ●     │   ← when needs-attention
│ [chip] /Users/qu…/work/gitlab/nusto-infra    │
└──────────────────────────────────────────────┘
```

**Row container**:
- Padding: `top/bottom 3px`, `leading 30px`, `trailing 12px` (30 lines up under the tab title's start).
- Height: 20px, single line.
- Font: 11px (one tier smaller than the 13px tab title).
- Color: `#8c8f95` (Palette `subtleText`-equivalent). Hover: `#cfd1d5` + bg `rgba(255,255,255,0.02)`.
- ⌘-hover: bg `rgba(108,208,232,0.06)` + 2px cyan inset on the leading edge — the affordance for "⌘+click reveals in Finder."
- Click without modifier: nothing (click on the parent tab is what selects the workspace).
- ⌘-click: `NSWorkspace.shared.activateFileViewerSelecting([cwd])` — reveals the cwd in Finder, highlighting the folder.

**Path display**:
- Tilde-substitute: replace user home prefix with `~/`.
- Leading-ellipsis truncation: `Text(path).lineLimit(1).truncationMode(.head)`. SwiftUI's `.head` truncation already produces the "倒过来省略" the user asked for — no custom width measurement needed.
- Tooltip with full path: `.help(path)` on the row. Useful when the truncation hides middle path components.

**Chip** (14 × 14, rounded 3px):
- Stacked SwiftUI `RoundedRectangle` (background) + `Image`/`Path` (glyph) inside a `ZStack`.
- Per-tool color (V2 muted brand for all; T3 gradient for Codex):

| `AIKind` | Chip background | Glyph color | Glyph |
| --- | --- | --- | --- |
| `.claudeCode` | `rgba(217,119,87,0.22)` | `#FFB29A` | 8-spoke asterisk |
| `.codex` | `linear-gradient(180°, rgba(139,108,255,0.55) → rgba(83,136,232,0.55))` + `inset 0 0 0 0.5 rgba(160,140,255,0.20)` border | `#E8E0FF` | `>_` chevron + horizontal underscore |
| `.gemini` | `rgba(26,115,232,0.22)` | `#7DB3FF` | 4-point sparkle |
| `.cursorAgent` | `rgba(255,255,255,0.05)` + `inset 0 0 0 1 rgba(255,255,255,0.18)` | `#e0e0e0` | filled cursor arrow |
| `.aider` | `rgba(122,68,68,0.30)` | `#E89A8A` | `ai` lowercase mono text |
| `.ghCopilot` | `rgba(155,224,140,0.16)` | `#9EE37D` | two-circle face glyph |
| `.continueDev` | `rgba(120,88,245,0.22)` | `#B49DFF` | chevron arrow |
| `nil` (excluded) | — | — | — |
| (future / unknown AI) | `rgba(255,255,255,0.06)` | `#9aa0a6` | 5-dot node-pattern |

The Codex gradient is the only chip not flat-color — the user wanted it to read as "alive" matching the actual Codex CLI app icon.

**Red dot (P1)**:
- 6 × 6 circle, `#ff5151`, positioned `top: -2, trailing: -2` of the chip (so it sits half outside the chip).
- 1.5px ring of the parent sidebar bg color (`#0d0e10`-ish) around the dot to keep it from blending into adjacent chip pixels.
- Rendered when the AI session has `needsAttention = true`. The signal source for this flag is out of scope for this spec — for now, plumb a `hasAttention: Bool` parameter through and default to `false`. Wire it up in a follow-up plan once the attention-detection logic is decided.
- This **replaces** the previous space-level alert dot (the existing `AlertDot` in `WorkspaceTabRow`) — alert moves down from the tab to the specific subtitle row that needs attention. The space-level dot can be re-introduced as a roll-up indicator later (e.g. red if any subtitle row in the space has it), but is not required by this spec.

### 7.3 Layout — always-expanded tabs

- Every tab's subtitle list is always rendered (no folding affordance).
- Empty list: tab renders unchanged (no subtitle area, no whitespace below). Today's `WorkspaceTabRow` is `min-height 34`; with subtitles, the tab plus its rows form one VStack inside the row container.
- Active state: existing 3px cyan capsule on the leading edge of the tab row stays unchanged. Subtitle rows are visually associated with the tab above them via 30px indent + smaller font; no additional active-state treatment on subtitle rows.
- Sidebar height grows naturally; the existing `Spacer` below the spaces section absorbs slack.
- **Reactivity**: subtitle rows are derived from the live pane tree. When an AI process exits (terminal pane closes, executable changes), the corresponding row disappears in the next layout pass without explicit invalidation — `Workspace.aiSessions` is computed from `paneTree`, which is `@Published` on `WorkspaceController`.

### 7.4 Files touched

| File | Change |
| --- | --- |
| `Sources/Terminal/AIKind.swift` (new) | `enum AIKind`, `init(executable:)` detector |
| `Sources/Terminal/TerminalProcess.swift` | Add `aiKind: AIKind?`, set in init |
| `Sources/Pane/Pane.swift` | Computed `aiKind: AIKind?` |
| `Sources/Sidebar/AIIcon.swift` (new) | The 14×14 chip view (background + glyph + optional red badge) |
| `Sources/Sidebar/AISubtitleRow.swift` (new) | Single subtitle row (chip + path + ⌘-click + hover) |
| `Sources/Sidebar/AIIconGlyphs.swift` (new) | `Path` factories for the 8 glyphs |
| `Sources/Sidebar/WorkspaceTabRow.swift` | Render subtitle rows under the tab; remove `AlertDot` from this row (moves to subtitle level) |
| `Sources/Sidebar/SidebarShell.swift` | Iterate `workspace.aiSessions` to build subtitle rows |
| `Sources/Workspace/Workspace.swift` | Helper computed `aiSessions: [Pane]` filtering panes with non-nil `aiKind` |

### 7.5 Out of scope (this spec)

- Auto-detection logic for "needs attention" (idle prompt, error, completion). The spec wires the `hasAttention` flag through but doesn't implement the source signal.
- Subtitle row's right-click context menu (e.g. "Reveal in Finder", "Copy path") — can be added later; ⌘+click is enough for v1.
- Re-introducing a roll-up red dot on the parent tab when any of its subtitle rows have alerts — left for follow-up.
- Multi-AI per workspace activity sorting (e.g. most-recently-active first) — render in pane-tree order for v1.

---

## 8. Open questions

**None at design time.** The Atlas non-adjacent-during-selection behavior (§2.1) is the only place where intent had to be inferred; it's called out explicitly there. If the user reads the spec and disagrees with that interpretation, it changes a single multiplier.

---

## 9. Implementation phasing (preview)

The implementation plan (next step, via `writing-plans`) will likely sequence as:

1. **Codex parser fix** (smallest, isolated, ships value immediately even before UI changes)
2. **App rename** (1-line touches + xcodegen)
3. **Atlas line states + selected label** (self-contained file set)
4. **Settings unified style** (per-pane, can split into sub-tasks)
5. **Quota bar redesign** (depends on parser fix landed)
6. **Sidebar transition animation** (no dependencies but needs careful manual QA)
7. **Spaces subtitle list** (largest; new model + 3 new files; sequence last so the rename + sidebar animation are stable underneath it)

Each phase ships independently; nothing in (1–6) is blocked by (7).
