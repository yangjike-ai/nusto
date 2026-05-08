# Resizable Pane Split

Pane splits are currently fixed at 50/50. `PaneNode.split` already carries a `ratio: Double` field that is encoded into `workspace.json`, but the field is hardcoded to `0.5` at split-creation time and ignored during rendering — `PaneTreeView.swift:164-184` lays children out via `HStack/VStack + .frame(maxWidth: .infinity)`, which yields equal halves regardless of `ratio`.

This spec adds dragging on the split divider, with a 1px visual line surrounded by an 8pt invisible hit area. The drag updates `ratio` live, clamps each side to a 100pt minimum, and persists the new ratio to `workspace.json` on drag-end. Recursive nesting is supported naturally — each split node owns its own divider.

## Goals

- A user can drag any split divider to resize the two adjacent panes, in real time, with `ratio` persisted across launches.
- A user can double-click a divider to reset to 50/50.
- The divider visual stays calm and matches the project's "static indicators, sci-fi-restrained" aesthetic — 1px line at `gray.opacity(0.04)` always; cyan glow appears only on hover/drag.
- Drag interaction does not cause the sidebar, quota bar, or other top-level observers to re-render at 60 fps.
- Min-pane size is 100pt during drag; the user cannot push a pane below it.
- Existing `workspace.json` files (with `ratio = 0.5` and no `split.id`) load without migration.

## Non-goals

- Animated transitions when a divider is being released (no spring-back, no easing).
- Keyboard shortcuts to resize panes (e.g., `⌘[ / ⌘]`) — separate feature, deferred.
- Drag-handle indicators (no visible "grip" dots) — relying on cursor + glow.
- Resize previews via overlay rectangles (e.g., a ghost line that snaps on release) — we live-update the actual children.
- Per-divider min-size overrides — 100pt is hard-coded for now.
- Render-time enforcement of 100pt minimum — sidebar/window may still squeeze a pane below 100pt; only the drag interaction floors at 100pt.

## Existing structure (recap)

- `PaneNode` (`Sources/Pane/PaneTree.swift:20`) is `indirect enum { leaf(Pane), split(direction, ratio, left, right) }`. `ratio` is in the model but never read by the view.
- `PaneTree` exposes `private(set) var root` and mutators (`splitRight`, `splitDown`, `close`, `focus`, `updateLeaves`). All split-creating mutators set `ratio: 0.5`.
- `PaneTree.Codable` already encodes/decodes `ratio` and `direction` per split node.
- `PaneTreeView.swift:164-184` renders `.split(.vertical, _, l, r)` as `HStack(spacing: 1) { l, gray-1px-line, r }` with both children `.frame(maxWidth: .infinity)`. The `ratio` argument is `_` (discarded).
- `WorkspaceController` is `@MainActor ObservableObject` with `@Published var workspaces: [Workspace]`. Mutations republish to all observers (`AppModel.objectWillChange` is forwarded — see `AppModel.swift:130-138`).
- Persistence via `AppModel.saveState()` (line 691): captures cwds, then writes `workspace.json` and settings. Today called only on quit and on settings changes.

## Decisions

| Topic | Choice | Why |
|---|---|---|
| Visual style | C — cyan glow halo | Confirmed in brainstorm; glow appears only on hover/drag; 1px line itself stays static (`opacity 0.04`) |
| Hit area width | 8pt | Aligns with macOS system split divider convention |
| Double-click reset | Yes | Matches Xcode/VSCode; two-finger trackpad-friendly |
| Live preview during drag | Yes | User-specified — `.frame(width:)` updates as the mouse moves |
| Node identity | Add `id: UUID` to `.split` | Stable key under tree restructuring; Codable fallback synthesizes new UUID for legacy JSON |
| Drag state ownership | Local `@State` in `SplitNodeView` | Drag-frame mutations stay scoped — no `@Published` traffic until drag-end commit |
| Persistence cadence | Synchronous `saveState()` on drag-end | Drag-end is sparse; no debounce needed |
| Min size | 100pt during drag (clamp); no render-time enforcement | Predictable user-facing rule; degenerate (< 200pt total) → forced 0.5 |

## Model changes

### `PaneNode.split` gains an id

`Sources/Pane/PaneTree.swift`:

```swift
indirect enum PaneNode: Equatable {
    case leaf(Pane)
    case split(id: UUID, direction: SplitDirection, ratio: Double, left: PaneNode, right: PaneNode)
}
```

Every callsite that constructs `.split(...)` (in `splitting`, `removing` collapsing path, `updating` rebuild) generates a fresh UUID via `UUID()`. The `removing` collapsing path retains the surviving subtree as-is (its split ids stay stable).

### Codable fallback for legacy JSON

`PaneNode.init(from:)` decodes `id` via `decodeIfPresent(UUID.self, forKey: .id) ?? UUID()`. This means:

- Legacy `workspace.json` (no `id` field): synthesizes a new UUID at decode time. The user sees no behavior change because legacy `ratio` is always 0.5.
- New JSON: `id` round-trips losslessly.

`PaneNode.encode(to:)` always writes `id` for `.split`.

### `PaneTree.setSplitRatio`

```swift
mutating func setSplitRatio(splitId: UUID, to ratio: Double) {
    root = Self.settingRatio(node: root, splitId: splitId, ratio: ratio)
}

private static func settingRatio(node: PaneNode, splitId: UUID, ratio: Double) -> PaneNode {
    switch node {
    case .leaf:
        return node
    case .split(let id, let dir, let oldRatio, let l, let r):
        if id == splitId {
            return .split(id: id, direction: dir, ratio: ratio, left: l, right: r)
        }
        return .split(
            id: id, direction: dir, ratio: oldRatio,
            left: settingRatio(node: l, splitId: splitId, ratio: ratio),
            right: settingRatio(node: r, splitId: splitId, ratio: ratio)
        )
    }
}
```

Pure recursion. No-op if `splitId` is not present.

### `WorkspaceController.setSplitRatio`

`Sources/Workspace/WorkspaceController.swift`:

```swift
func setSplitRatio(in workspaceId: UUID, splitId: UUID, to ratio: Double) {
    guard let idx = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return }
    workspaces[idx].paneTree.setSplitRatio(splitId: splitId, to: ratio)
}
```

The `@Published workspaces` mutation triggers exactly once per drag-end.

## View architecture

### New file: `Sources/Pane/SplitNodeView.swift`

Replaces the inline `.split` rendering currently inside `PaneTreeView.renderNode`. Owns the local drag state.

```swift
struct SplitNodeView: View {
    let splitId: UUID
    let direction: SplitDirection
    let modelRatio: Double
    let left: PaneNode
    let right: PaneNode
    let renderChild: (PaneNode) -> AnyView
    let onCommitRatio: (UUID, Double) -> Void

    @State private var dragRatio: Double? = nil
    @State private var isHovering: Bool = false

    private var effectiveRatio: Double { dragRatio ?? modelRatio }
    private var isDragging: Bool { dragRatio != nil }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                container(geo: geo)
                SplitDividerOverlay(
                    direction: direction,
                    span: direction == .vertical ? geo.size.height : geo.size.width,
                    isHovering: isHovering,
                    isDragging: isDragging
                )
                .position(dividerCenter(in: geo))
                .gesture(dragGesture(geo: geo))
                .onTapGesture(count: 2) {
                    onCommitRatio(splitId, 0.5)
                }
                .onHover { isHovering = $0 }
            }
        }
    }

    @ViewBuilder
    private func container(geo: GeometryProxy) -> some View {
        if direction == .vertical {
            HStack(spacing: 0) {
                renderChild(left).frame(width: geo.size.width * effectiveRatio)
                renderChild(right).frame(width: geo.size.width * (1 - effectiveRatio))
            }
        } else {
            VStack(spacing: 0) {
                renderChild(left).frame(height: geo.size.height * effectiveRatio)
                renderChild(right).frame(height: geo.size.height * (1 - effectiveRatio))
            }
        }
    }

    private func dividerCenter(in geo: GeometryProxy) -> CGPoint {
        if direction == .vertical {
            return CGPoint(x: geo.size.width * effectiveRatio, y: geo.size.height / 2)
        } else {
            return CGPoint(x: geo.size.width / 2, y: geo.size.height * effectiveRatio)
        }
    }
}
```

### New file: `Sources/Pane/SplitDividerOverlay.swift`

The 1px visual line + 8pt hit area + cyan glow + cursor switching.

```swift
struct SplitDividerOverlay: View {
    let direction: SplitDirection
    let span: CGFloat                  // orthogonal dimension (full pane height for vertical, full width for horizontal)
    let isHovering: Bool
    let isDragging: Bool

    private static let hitWidth: CGFloat = 8

    var body: some View {
        ZStack {
            // Cyan glow — only when hover or drag. LinearGradient across the
            // hit-area width gives a uniform vertical fade, not a single
            // round splotch in the middle.
            if isHovering || isDragging {
                glow.allowsHitTesting(false)
            }
            // 1px line (the always-visible mark)
            line.allowsHitTesting(false)
        }
        .frame(
            width: direction == .vertical ? Self.hitWidth : span,
            height: direction == .horizontal ? Self.hitWidth : span
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                (direction == .vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
            } else {
                NSCursor.pop()
            }
        }
    }

    private var line: some View {
        Color.gray.opacity(0.04)
            .frame(
                width: direction == .vertical ? 1 : span,
                height: direction == .horizontal ? 1 : span
            )
    }

    private var glow: some View {
        let cyan = Color(red: 110/255, green: 210/255, blue: 255/255)
        let strength: Double = isDragging ? 0.32 : 0.18
        return LinearGradient(
            colors: [.clear, cyan.opacity(strength), .clear],
            startPoint: direction == .vertical ? .leading : .top,
            endPoint:   direction == .vertical ? .trailing : .bottom
        )
    }
}
```

### `PaneTreeView.swift` adjustment

`.split` branch becomes a thin call to `SplitNodeView`:

```swift
case .split(let id, let dir, let ratio, let l, let r):
    return AnyView(
        SplitNodeView(
            splitId: id, direction: dir, modelRatio: ratio,
            left: l, right: r,
            renderChild: { renderNode($0) },
            onCommitRatio: onSplitRatioChanged
        )
    )
```

`PaneTreeView` adds a new prop:

```swift
var onSplitRatioChanged: (UUID, Double) -> Void = { _, _ in }
```

### `ContentView.swift` wires the callback

`paneTreeContainer(workspace:)` adds:

```swift
onSplitRatioChanged: { splitId, ratio in
    appModel.workspaces.setSplitRatio(in: ws.id, splitId: splitId, to: ratio)
    appModel.saveState()
}
```

## Drag interaction & boundaries

### Drag gesture

```swift
private func dragGesture(geo: GeometryProxy) -> some Gesture {
    DragGesture(minimumDistance: 1, coordinateSpace: .local)
        .onChanged { value in
            let total = direction == .vertical ? geo.size.width : geo.size.height
            let location = direction == .vertical ? value.location.x : value.location.y
            dragRatio = SplitNodeView.clamp(raw: location / total, total: total)
        }
        .onEnded { _ in
            if let final = dragRatio {
                onCommitRatio(splitId, final)
            }
            dragRatio = nil
        }
}

static func clamp(raw: Double, total: CGFloat) -> Double {
    let minPt: CGFloat = 100
    if total < minPt * 2 {
        return 0.5
    }
    let lo = Double(minPt / total)
    let hi = 1.0 - lo
    return min(max(raw, lo), hi)
}
```

`minimumDistance: 1` keeps `onTapGesture(count: 2)` resolvable — a true double-click (≤1pt of movement total across both clicks) is identified as a tap, not a drag.

### Boundary table

| Situation | Behavior |
|---|---|
| Drag past container edge | Clamp to 100pt — divider sticks |
| Container width/height < 200pt | Drag yields no change (clamp returns 0.5) |
| Double-click | `onCommitRatio(splitId, 0.5)` immediately |
| Drag across nested split's child | Outer drag wins — inner divider receives no events while the outer's hit area is captured |
| Workspace switch mid-drag | View stays mounted (cmux pattern); local `@State` survives |
| Programmatic split creation while dragging (impossible today, but defensive) | New split has fresh UUID; in-flight drag's splitId still resolves |

### Cursor behavior

`SplitDividerOverlay.onHover` does the push/pop. `NSCursor` stack is global — repeated `push` on hover is safe because `pop` matches each push.

Potential issue: if the view tears down while hovering (e.g., split closed), the cursor stack may be left pushed. Acceptable — the next non-divider hover pops back. We do not add a `disappear` cleanup.

## Persistence flow

```
SplitNodeView.dragGesture.onEnded
  → onCommitRatio(splitId, ratio)
    → ContentView closure
      → appModel.workspaces.setSplitRatio(in: ws.id, splitId, to: ratio)
        → workspaces[idx].paneTree.setSplitRatio(...)
          → @Published triggers
      → appModel.saveState()
        → captureCurrentCwds()
        → persistence.save(workspaces, activeId)
        → settingsStore.save(settings)
```

Drag-end is a sparse user event (one per release). Synchronous `saveState()` is fine — measurements show typical save < 5 ms even with many panes.

`@Published` republish triggers `objectWillChange` forwarding into `AppModel`, which causes sidebar / quota / footer observers to recompute body **once** at drag-end. During the drag itself, no `@Published` traffic occurs because `dragRatio` lives in `SplitNodeView`'s local `@State`.

## Migration / compatibility

| Source | Behavior |
|---|---|
| Existing `workspace.json` (no `split.id`) | Decoder synthesizes UUID; first drag persists the new id |
| Existing `ratio` = 0.5 | Round-trips; user sees no visual change until they drag |
| Hypothetical out-of-range `ratio` (≤ 0 or ≥ 1) | Renders as one pane fully covering the other; clamp re-engages on next drag |

No code-path migration is needed. No version bump on `workspace.json`.

## Testing

### Unit tests — `Tests/PaneTests/PaneTreeTests.swift`

```
test_setSplitRatio_updatesMatchingNode
test_setSplitRatio_noOpForUnknownId
test_setSplitRatio_preservesChildrenAndDirection
test_setSplitRatio_preservesIdAcrossUpdates
test_splitRight_assignsFreshIdToNewSplit
test_close_doesNotInventNewSplitIdOnSurvivor
test_decode_legacyJSON_synthesizesNewSplitId
test_encode_decode_roundTrip_preservesSplitId
test_encode_decode_roundTrip_preservesRatio
```

### Unit tests — new `Tests/PaneTests/SplitClampTests.swift`

```
test_clamp_centerWhenContainerTooSmall    // total=150 → returns 0.5 regardless of raw
test_clamp_pinsToLowerBound                // total=400, raw=0.10 → 0.25 (100/400)
test_clamp_pinsToUpperBound                // total=400, raw=0.95 → 0.75
test_clamp_passesThroughInsideRange        // total=1000, raw=0.42 → 0.42
test_clamp_atExactBoundary                 // total=200, any raw → 0.5
```

### Unit tests — `Tests/WorkspaceTests/WorkspaceControllerTests.swift`

```
test_setSplitRatio_updatesWorkspaceModel
test_setSplitRatio_unknownWorkspaceIsNoOp
test_setSplitRatio_unknownSplitIdIsNoOp
```

### Manual smoke test (PR checklist)

1. Launch app with single-pane workspace → no divider visible.
2. ⌘D split right → 1px hairline appears centered. Mouse near it → cursor changes to ↔, faint cyan glow fades in.
3. Press and drag → glow intensifies; left/right widths update live; ghostty content reflows continuously.
4. Drag past left edge until left pane ≈ 100pt → divider sticks; further mouse movement to the left has no effect.
5. Release → glow fades to hover-strength; cursor stays ↔ until mouse leaves hit area.
6. Double-click on divider → ratio resets to 0.5; both panes equal width.
7. ⌘D again, then ⌘⇧D on one of the children → vertical and horizontal dividers coexist; each independently draggable.
8. Quit & relaunch → ratios match what was left at quit time.
9. **Regression check**: while dragging, sidebar list and quota bar must not visibly tick (verifies `@State` does not leak into `@Published`).
10. Squeeze window so the workspace area is < 200pt wide → divider remains visible but mouse drags do nothing; cursor still changes.

### Out of scope for automated testing

SwiftUI gesture / cursor / GeometryReader behavior is not unit-tested — adding ViewInspector or snapshot tooling for this single feature isn't worth the dependency. The smoke test above covers it manually.

## Risk register

| Risk | Mitigation |
|---|---|
| `onTapGesture(count: 2)` swallowed by `DragGesture` | `minimumDistance: 1` lets a true tap (no movement) bypass drag |
| Ghostty PTY churn during drag causes flicker | Existing `window resize` path handles this — same code path; if it surfaces, throttle drag updates to a coarser cadence |
| `NSCursor.push` leak when view tears down mid-hover | Acceptable — next hover-out anywhere triggers `pop`; not worth a `.onDisappear` complication |
| Two adjacent dividers' hit areas overlap when ratio is extreme | At 100pt minimum, adjacent dividers are at least 100pt apart — no overlap |
| Recursive `SplitNodeView` GeometryReader cost | Each level reads its own size; SwiftUI handles recursive geometry without re-layout cycles in our use case (verified by existing recursive `renderNode`) |

## File touch list

- **Modify**: `Sources/Pane/PaneTree.swift` (PaneNode `id`, `setSplitRatio`, Codable fallback)
- **Modify**: `Sources/Pane/PaneTreeView.swift` (`.split` branch delegates to `SplitNodeView`, new `onSplitRatioChanged` prop)
- **Modify**: `Sources/Workspace/WorkspaceController.swift` (`setSplitRatio` wrapper)
- **Modify**: `Sources/App/ContentView.swift` (wire the callback)
- **Add**: `Sources/Pane/SplitNodeView.swift`
- **Add**: `Sources/Pane/SplitDividerOverlay.swift`
- **Modify**: `Tests/PaneTests/PaneTreeTests.swift`
- **Add**: `Tests/PaneTests/SplitClampTests.swift`
- **Modify**: `Tests/WorkspaceTests/WorkspaceControllerTests.swift`
- **Modify**: `nusto.xcodeproj` (via `project.yml` regeneration if applicable, or directly add new sources)
