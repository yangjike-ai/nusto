# State Transition Animations — Design Spec

**Date:** 2026-05-05
**Scope:** P0 modals (3) + P1 inline transitions (10) + Atlas Full Mode UX redesign

## Background

User feedback: state transitions across the app feel abrupt. The trigger complaint
was the Memory Picker — `if showMemoryPicker { … }` in `ContentView.swift:43-57`
appears and disappears with zero animation, while the same file's Atlas mode (line
38-42) declares `.transition(.scale(1.05).combined(with: .opacity))` but never
triggers because the surrounding `ZStack` lacks `.animation(...)` and the toggle
isn't wrapped in `withAnimation`.

The audit found ~17 surfaces lacking animation. After scope discussion, this spec
covers the 13 highest-impact ones (3 modals + 10 inline). Small badge / hover-
opacity polish (Settings search, Update/Remote badges, Quota hover, etc.) is
explicitly **out of scope**.

User also raised an additional UX concern about Atlas Full Mode beyond animation:
it covers the entire window, the close button is hard to find, and there's no
"escape to where I was" affordance. Atlas redesign is folded into this spec.

## Goals

- Modal entries (Memory Picker, Palette, Save Selection, Atlas) animate in/out
  with a consistent scale-and-fade.
- Atlas Full Mode becomes an inset modal with a discoverable close button and
  multiple obvious escape paths.
- Common inline state swaps (rename ↔ name, status pills, list disclosure)
  crossfade instead of popping.
- Reduce-Motion accessibility setting honored uniformly.
- One small set of named animation/transition tokens lives in `Aesthetic/`
  rather than being inlined ad hoc per call site.

## Non-Goals

- No snapshot or visual-regression testing infrastructure (defer until there's
  more animation surface to justify it).
- No animation for tiny badges, hover opacity changes, or per-row state pills
  (P2 list in audit, deferred).
- No spring physics — sticking with cubic-bezier curves for brand consistency.

## Scope: 13 In-Scope Sites

**P0 modals (3):**
1. `ContentView.swift:43-57` — `MemoryPickerSheet` + scrim
2. `ContentView.swift:58-70` — `PaletteHostView` + scrim
3. `ContentView.swift:71-87` — `SaveSelectionAsMemoryModal` + scrim

**Atlas Full Mode (UX redesign + animation):**
- `ContentView.swift:38-42` (host site)
- `Atlas/UI/AtlasFullMode.swift` (becomes inset)
- `Atlas/UI/AtlasToolbar.swift:72-74` (close button redesign)

**P1 inline (10):**
4. `Sidebar/WorkspaceTabRow.swift:81-92` — name ↔ rename input
5. `Sidebar/WorkspaceTabRow.swift:100-106` — active-tab cyan capsule
6. `Sidebar/AISubtitleRow.swift:42-47, 69-81` — affordance line + status glyph
7. `Pane/PaneSearchOverlay.swift:87-106` — search status slot
8. `Pane/ContextPopover/ContextPopoverContent.swift:22-36` — empty ↔ category list
9. `Pane/ContextPopover/CategoryList.swift:26-38` — category expand/collapse
10. `Pane/ContextPopover/EvictSuggestPanel.swift:30-53` — evict candidate appears
11. `Atlas/UI/AtlasFullMode.swift:27-32` — empty ↔ populated graph
12. `Atlas/UI/AtlasGraphView.swift:107-110` — "Computing layout…" message
13. `PaletteHost/PaletteHost.swift:95-167` — result-area router (memory/context/pane/all)

## §1 — Shared Animation Tokens

**New file:** `Sources/Aesthetic/ModalTransition.swift`

```swift
extension Animation {
    /// 0.16s easeInOut. For tiny inline swaps (status pills, capsules, name
    /// fields, single-line content). Faster than nustoBar so micro-changes
    /// don't feel laggy.
    static let nustoInline = Animation.easeInOut(duration: 0.16)

    /// Alias of nustoBar's curve (0.22s cubic-bezier(.32,.72,0,1)) used for
    /// modal scrims. Same curve, different semantic name so call sites read
    /// clearly.
    static let nustoModal = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.22)
}

extension AnyTransition {
    /// Scale 1.05 → 1.0 + opacity. For centered modal panels.
    static let nustoModal: AnyTransition =
        .scale(scale: 1.05).combined(with: .opacity)
}
```

`Aesthetic/BarTransition.swift` (existing) already provides `Animation.nustoBar`
and `AnyTransition.nustoBar`; those are reused unchanged.

**Reduce-Motion helpers** (same file):

```swift
@inlinable
func nustoAnimation(_ animation: Animation, reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : animation
}
```

Call sites use `nustoAnimation(.nustoModal, reduceMotion: rm)`. With Reduce
Motion enabled, the helper returns `nil`, transitions still trigger but at
zero duration → state changes are instantaneous, never stuck.

## §2 — Atlas Full Mode Redesign

### Layout: Inset Modal

`AtlasFullMode` is wrapped in a new `AtlasFullModeContainer` view that owns
the scrim, inset, and close-on-tap behavior.

**New file:** `Sources/Atlas/UI/AtlasFullModeContainer.swift`

```swift
struct AtlasFullModeContainer: View {
    @ObservedObject var store: MemoryStore
    let reduceMotion: Bool
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture { onClose() }
                .transition(.opacity)
                .zIndex(0)

            AtlasFullMode(store: store, onClose: onClose)
                .padding(EdgeInsets(top: 28, leading: 28, bottom: 28, trailing: 28))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Palette.cyan.opacity(0.18), lineWidth: 1)
                )
                .transition(.nustoModal)
                .zIndex(1)
        }
    }
}
```

Inset is **fixed 28pt on all four edges**, not a percentage — at the 800×500
minimum window size a percentage value gets too small to read as "inset".

### Host site (`ContentView.swift`)

```swift
if showAtlas {
    AtlasFullModeContainer(
        store: appModel.memoryStore,
        reduceMotion: appModel.settings.appearance.reduceMotion,
        onClose: { showAtlas = false }
    )
    .zIndex(10)
}
```

The ZStack containing modals gets:

```swift
.animation(
    nustoAnimation(.nustoModal, reduceMotion: appModel.settings.appearance.reduceMotion),
    value: showAtlas
)
```

(One `.animation(…value:)` per state variable, attached at the same level
as the `if showXxx` branch.)

### Trigger semantics

- `.nustoToggleAtlasFullMode` notification is **renamed** `.nustoOpenAtlasFullMode`.
- Sidebar button (`SidebarShell.swift:161-163`) and `⌘⇧M` shortcut both **only
  open** Atlas. If already open, no-op.
- Closing is exclusively via: ✕ button, scrim tap, Esc.

### Close button redesign (`AtlasToolbar.swift`)

**Current:** Small text button "⌘⇧M EXIT" at the right end of the toolbar.

**Replace with:**

- **Left end of toolbar (before "◢◤ MEMORY ATLAS" label):** 28×28pt rounded
  button with SF Symbol `xmark`. Background `Color.white.opacity(0.06)`. On
  hover: background `Color.red.opacity(0.18)`, border `Color.red.opacity(0.5)`,
  glyph color `Color.red.opacity(0.9)`. Click → `onClose()`.
- **Right end of toolbar:** Small dimmed hint text `⌘⇧M · ESC`, not a button —
  just a discoverability cue for keyboard users.
- `.onExitCommand { onClose() }` on `AtlasFullMode` is preserved.

### Escape Routes (final)

1. ✕ button (top-left of toolbar) — most discoverable
2. Click on the dim scrim outside the inset card
3. Esc key

(`⌘⇧M` and the sidebar button are open-only; not listed as escape routes.)

## §3 — P0 Modal Refactor (Shared Scrim Wrapper)

**New file:** `Sources/Aesthetic/ModalScrim.swift`

```swift
struct ModalScrim<Content: View>: View {
    @Binding var isPresented: Bool
    let reduceMotion: Bool
    /// Called when the user taps the scrim. If nil, scrim taps do nothing
    /// (use this when only programmatic dismissal is allowed). If non-nil,
    /// the closure is responsible for setting `isPresented = false` plus
    /// any other cleanup.
    let onScrimTap: (() -> Void)?
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            if isPresented {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture { onScrimTap?() }
                    .transition(.opacity)
                    .zIndex(0)
                content()
                    .transition(.nustoModal)
                    .zIndex(1)
            }
        }
        .animation(nustoAnimation(.nustoModal, reduceMotion: reduceMotion),
                   value: isPresented)
    }
}
```

Pushing dismissal logic to the caller (rather than the scrim setting
`isPresented = false` itself) lets PaletteHost's scrim tap call
`dismissPalette()` so its `paletteHost.reset()` cleanup runs.

### Call sites in `ContentView.swift`

Each of the three modal blocks collapses to:

```swift
ModalScrim(
    isPresented: $showMemoryPicker,
    reduceMotion: appModel.settings.appearance.reduceMotion,
    onScrimTap: { showMemoryPicker = false }
) {
    MemoryPickerSheet(
        store: appModel.memoryStore,
        onPick: { node in
            showMemoryPicker = false
            MemoryInjector.insert(node)
        },
        onCancel: { showMemoryPicker = false }
    )
}
.zIndex(20)
```

```swift
ModalScrim(
    isPresented: $showPalette,
    reduceMotion: appModel.settings.appearance.reduceMotion,
    onScrimTap: { dismissPalette() }
) {
    PaletteHostView(host: appModel.paletteHost)
        .padding(.top, 80)
        .frame(maxHeight: .infinity, alignment: .top)
}
.zIndex(30)
.onChange(of: appModel.paletteHost.isVisible) { vis in
    if !vis { showPalette = false }
}
```

```swift
ModalScrim(
    isPresented: Binding(
        get: { saveSelectionText != nil },
        set: { if !$0 { saveSelectionText = nil } }
    ),
    reduceMotion: appModel.settings.appearance.reduceMotion,
    onScrimTap: { saveSelectionText = nil }
) {
    if let initial = saveSelectionText {
        SaveSelectionAsMemoryModal(
            initialText: initial,
            projects: Array(Set(appModel.memoryStore.nodes.compactMap { $0.projectCwd })).sorted(),
            onSave: { req in
                _ = try? SaveSelectionAsMemory.writeMemory(req)
                saveSelectionText = nil
                Task { await appModel.memoryStore.refresh() }
            },
            onCancel: { saveSelectionText = nil }
        )
    }
}
.zIndex(40)
```

### Palette specifics

`dismissPalette()` no longer sets `showPalette = false` directly; it calls
`appModel.paletteHost.reset()` and lets the existing `onChange(of: isVisible)`
path drive `showPalette`. This keeps a single source of truth for visibility.

## §4 — P1 Inline Transitions

For each site below, the change is the same shape:

1. Wrap the conditional view (or each branch of a `ViewBuilder` switch) with
   `.transition(<chosen>)`.
2. Attach `.animation(nustoAnimation(<chosen>, reduceMotion: rm), value: <state>)`
   on the parent.
3. Where the state flip is driven by a callback (e.g. button press), prefer the
   declarative `.animation(_:value:)` form over `withAnimation { }`. Use
   `withAnimation` only where the state is touched outside a SwiftUI binding
   (e.g. `expanded.toggle()` in a `Button` action).

| #  | Site                                              | Animation     | Transition       |
|----|---------------------------------------------------|---------------|------------------|
| 4  | WorkspaceTabRow name ↔ rename                     | `.nustoInline`| `.opacity`       |
| 5  | WorkspaceTabRow active capsule                    | `.nustoInline`| `.opacity`       |
| 6  | AISubtitleRow affordance line + status glyph      | `.nustoInline`| `.opacity`       |
| 7  | PaneSearchOverlay status slot                     | `.nustoBar`   | `.opacity`       |
| 8  | ContextPopover empty ↔ category list              | `.nustoInline`| `.opacity`       |
| 9  | ContextPopover CategoryList expand/collapse       | `.nustoBar`   | `.nustoBar`      |
| 10 | ContextPopover EvictSuggestPanel candidate        | `.nustoBar`   | `.nustoBar`      |
| 11 | AtlasFullMode empty ↔ populated                   | `.nustoBar`   | `.opacity`       |
| 12 | AtlasGraphView "Computing layout…"                | `.nustoInline`| `.opacity`       |
| 13 | PaletteHost result-area router                    | `.nustoInline`| `.opacity`       |

For #11 specifically, the existing `Group { if isEmpty {...} else {...} }`
becomes a `ZStack` so SwiftUI can crossfade the two states; without it,
`.opacity` transitions on `Group` branches don't render reliably.

For #9, `expanded` is a `Set<UUID>` mutated inside a `Button` action;
that call must be wrapped: `withAnimation(.nustoBar) { expanded.toggle(id) }`.

For #6 status glyph: the spinner case uses `ProgressView` which has its own
intrinsic animation — the `.transition(.opacity)` only fades the spinner in/out,
it doesn't interfere.

### Reduce-Motion threading

The `reduceMotion` flag must reach every site. Existing patterns:

- `PaneTreeView` already takes a `reduceMotion: Bool` param — extend the same
  pattern to `ContextPopoverContent`, `CategoryList`, `EvictSuggestPanel`,
  `PaneSearchOverlay`, and `PaletteHostView` if not already plumbed.
- `WorkspaceTabRow` and `AISubtitleRow` are inside `SidebarShell`; thread
  `reduceMotion` from `appModel.settings.appearance.reduceMotion` down through
  the existing init signatures.
- `AtlasFullMode` and `AtlasGraphView` should read from a new
  `@Environment(\.reduceMotion)` value or accept a parameter — we'll pick the
  parameter route to match existing module style (no env-key proliferation).

## §5 — Testing & Verification

### Automated

1. **Build is clean:** `swift build` passes with no warnings introduced.
2. **All existing tests still pass:** `swift test` (RemoteTests, AtlasTests,
   AestheticTests, ContextTests, TerminalTests).
3. **New unit test** — `Tests/AestheticTests/AnimationTokenTests.swift`:
   - `nustoAnimation(.nustoInline, reduceMotion: true)` returns `nil`.
   - `nustoAnimation(.nustoInline, reduceMotion: false)` returns
     `.nustoInline`.
   - Same for `.nustoModal` and `.nustoBar`.
   - Constants exist: `Animation.nustoInline`, `Animation.nustoModal`,
     `AnyTransition.nustoModal`.

### Manual Smoke Test

Append to `docs/smoke-test.md` a new section "Animation regression":

```
## Animation regression (added 2026-05-05)

Open the app with system Reduce-Motion OFF.

Modals — expect 0.22s scale+fade in/out:
- [ ] ⌘⇧M opens Atlas with scale-and-fade entry; scrim dims around it
- [ ] Atlas top-left ✕ closes with scale-and-fade exit
- [ ] Click on dim scrim outside Atlas closes it
- [ ] Esc inside Atlas closes it
- [ ] Hover the ✕ button: red highlight appears
- [ ] ⌘P opens command palette with scale-and-fade
- [ ] Memory Picker (insert memory shortcut) scales-and-fades in/out
- [ ] Save Selection As Memory modal scales-and-fades in/out

Inline — expect crossfade or slide, never instant pop:
- [ ] Double-click workspace tab to rename: name fades to text field
- [ ] Switching active workspace: cyan indicator fades, doesn't pop
- [ ] AI session start in pane: subtitle accent line fades in
- [ ] Pane search overlay: status text crossfades between loading/count/no-match
- [ ] Context popover with empty memory: empty state fades to category list when memory loads
- [ ] Context popover category: expand/collapse slides from top + fades
- [ ] Atlas with no nodes vs. populated: crossfades, doesn't pop
- [ ] AtlasGraphView "Computing layout…" appears/disappears via fade
- [ ] Palette result types (memory/context/pane/all): tab switching crossfades

Reduce-Motion ON (System Settings → Accessibility → Display):
- [ ] All above transitions become instantaneous; nothing gets stuck
- [ ] Modals still close correctly via all three escape routes
```

### What's deliberately not tested

- Animation timing/curve assertions in unit tests — `XCTest` can't reliably
  measure 0.22s SwiftUI animations; not worth the harness.
- Snapshot tests — would require introducing a new test dependency for one
  feature batch.

## Open Risks

1. **PaletteHost binding refactor** (§3 specifics): swapping `showPalette = false`
   for the `onChange` path is a small behavior change. Verify the palette closes
   correctly on `paletteHost.reset()` and doesn't loop.
2. **`SaveSelectionAsMemory` modal binding** uses a custom `Binding` — make sure
   the dismissal flow still triggers the on-dispose state cleanup.
3. **Reduce-Motion plumbing** through Atlas/Context modules adds parameters to
   several views. Keep the surface minimal; if a view already has an `appModel`
   reference, read from it directly rather than threading another parameter.
4. **`AtlasFullMode` inset reduces graph area by ~12%.** If layout breaks at
   minimum window size (800×500 minus 56pt inset = 744×444 effective Atlas
   area), we may need to special-case smaller windows to use less inset
   (e.g., 16pt below a threshold). Verify in smoke test; spec deliberately
   keeps fixed 28pt for consistency unless this proves a real problem.

## File Summary

### New files
- `Sources/Aesthetic/ModalTransition.swift` — `.nustoInline`, `.nustoModal`,
  `nustoAnimation()` helper
- `Sources/Aesthetic/ModalScrim.swift` — generic scrim wrapper
- `Sources/Atlas/UI/AtlasFullModeContainer.swift` — Atlas inset + scrim host
- `Tests/AestheticTests/AnimationTokenTests.swift`

### Modified files
- `Sources/App/ContentView.swift` — replace 3 modal blocks with `ModalScrim`,
  Atlas mounted via `AtlasFullModeContainer`, add `.animation(…value:)` lines,
  rename `nustoToggleAtlasFullMode` → `nustoOpenAtlasFullMode` and switch to
  open-only semantics
- `Sources/Atlas/UI/AtlasFullMode.swift` — remove full-screen background, fix
  empty↔populated to use `ZStack` + `.transition(.opacity)`
- `Sources/Atlas/UI/AtlasToolbar.swift` — replace right-side text exit with
  left-side ✕ icon button + right-side dim hint text
- `Sources/Atlas/UI/AtlasGraphView.swift` — wrap "Computing layout…" with
  `.transition(.opacity)` + `.animation(.nustoInline, value: …)`
- `Sources/Sidebar/SidebarShell.swift` — rename notification post,
  thread `reduceMotion` if needed
- `Sources/Sidebar/WorkspaceTabRow.swift` — wrap rename swap and active capsule
- `Sources/Sidebar/AISubtitleRow.swift` — wrap affordance line and status glyph
- `Sources/Pane/PaneSearchOverlay.swift` — wrap status slot
- `Sources/Pane/ContextPopover/ContextPopoverContent.swift` — wrap empty↔list
- `Sources/Pane/ContextPopover/CategoryList.swift` — wrap expand with
  `withAnimation(.nustoBar)` + `.transition(.nustoBar)`
- `Sources/Pane/ContextPopover/EvictSuggestPanel.swift` — wrap candidate
- `Sources/PaletteHost/PaletteHost.swift` — wrap result-area router
- `docs/smoke-test.md` — append "Animation regression" section
- Notification name reference: any other call sites of
  `nustoToggleAtlasFullMode` (search-and-replace)

### Out of scope (P2, deferred)
- `Settings/SettingsRoot.swift` search button + results
- `Settings/AboutPane.swift` heartbeat error + update status enum
- `Update/UpdateStatusButton.swift` attention badge
- `Remote/RemoteStatusButton.swift` badges + progress spinner
- `Quota/QuotaBarView.swift` visibility + hover opacity
- `Sidebar/SidebarShell.swift:130` accent line opacity
- `Pane/ContextPopover/InventoryRow.swift:49` cached opacity
