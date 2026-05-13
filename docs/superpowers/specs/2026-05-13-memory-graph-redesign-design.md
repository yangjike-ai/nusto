# Memory Graph Redesign — Obsidian-style relationship graph

**Date:** 2026-05-13
**Status:** Design (ready for implementation plan)
**Owner:** quying

## Overview

Rebuild the Atlas memory graph (`Sources/Atlas/UI/AtlasGraphView.swift` and friends) so it visually and interactively matches Obsidian's relationship graph: organic clustering around hubs, faint always-on edge web, sqrt-degree node sizing, zoom-aware labels, purple focus accent, and pan + zoom interaction. The rebuild also lifts the performance ceiling from ~500 nodes (current SwiftUI ForEach + O(N²) physics) to tens of thousands (Metal instanced rendering + Barnes-Hut quadtree).

The data layer (`MemoryStore`, `MemoryParser`, `EdgeBuilder`) is untouched. The physics engine keeps its public API but swaps its internal force computation. The rendering layer is replaced entirely.

## Goals

- Visual parity with Obsidian's graph view at rest, mid-zoom (focus reveal), and maximum zoom (all labels).
- Free pan + zoom with mouse-anchored zoom; ⌘0 / toolbar "fit" to reset.
- Scale headroom up to ~10 000 nodes without UI jank, with the architecture remaining extensible to ~50 000.
- No change to upstream consumers: `AtlasFullMode`, `MemoryStore.engine`, `pinnedByDrag`, `selectedNodeId` binding, reveal animation, loading orbit, sidebar / detail panel.

## Non-goals

- Source-color semantics on nodes (current `node.source.color` use is dropped from rendering — pure grayscale with purple focus).
- Visual distinction between explicit edges and similarity edges (both render the same way; `showSimilarityEdges` continues to toggle inclusion).
- Any user-facing settings panel for graph tuning. Parameters are hardcoded to defaults tuned to match Obsidian.
- Cluster glow halos (`AtlasGraphView.clusterBackground`).
- Continuous live "breathing" wobble on idle. Post-data burst alpha is kept.
- Live-region accessibility for individual nodes beyond a button-list overlay over the MTKView.
- Multi-select, box-select, right-click menus, automatic community grouping, label collision avoidance.

## Decisions (recorded from brainstorm)

| # | Decision | Rationale |
|---|---|---|
| Q1 | Add pan + zoom interaction | Obsidian's "zoom in to read labels, zoom out for overview" UX requires it. |
| Q2 | Pure grayscale at rest, purple focus accent | 90 %+ of nodes share one source (`obsidian`); source colors add noise without information. Aligns with `Palette.purpleClaude` loading orbit. |
| Q3 | All edges always visible, unified gray (~8 % alpha) | Obsidian's "background relationship web" is its signature visual; current hover-only edges leave the canvas empty. |
| Q4 | Sqrt scaling, uncapped | `r = 2 + sqrt(degree) * 1.6` matches Obsidian's hub/leaf ratio (~1:3.7) without runaway hub size. |
| Q5 | Zoom-aware label policy | At zoom < 0.6 no labels; 0.6–1.0 focused only; 1.0–1.8 hubs (deg ≥ 5) + focused + neighbours; ≥ 1.8 all. Makes pan + zoom pay off. |
| Q6 | Rewrite layout for organic clustering; drop cluster glow; drop continuous breathing (keep burst) | Current grid distribution is the largest visual gap vs Obsidian; glows fight the edge web and don't compose with zoom; idle breathing is wasted GPU/CPU. |
| Q7 | Hardcoded parameters, no settings panel | Defaults are the design output; exposing knobs pushes "make it look good" responsibility back to the user. |
| Impl | MTKView + Metal instanced rendering + Barnes-Hut O(N log N) physics | Target scale (thousands → tens of thousands) eliminates SwiftUI `ForEach` and SpriteKit `SKShapeNode` from the candidate set. |

## Architecture

Four-layer split. Data and physics layers keep their public surface; rendering and interaction layers are new.

```
┌────────────────────────────────────────────────────────┐
│ 1. Data    MemoryStore  (unchanged)                    │
│            nodes, edges, showSimilarityEdges            │
└────────────────────┬───────────────────────────────────┘
                     │ @Published
┌────────────────────▼───────────────────────────────────┐
│ 2. Physics LiveLayoutEngine  (public API unchanged)    │
│            ├─ BarnesHutQuadtree   (new, O(N log N))    │
│            └─ positions @ 30 Hz                        │
└────────────────────┬───────────────────────────────────┘
                     │
┌────────────────────▼───────────────────────────────────┐
│ 3. Render  Metal                                       │
│            ├─ GraphMetalView (NSViewRepresentable)     │
│            ├─ GraphRenderer  (MTKViewDelegate)         │
│            │     ├─ pipeline_nodes  (instanced SDF)    │
│            │     └─ pipeline_edges  (line list)        │
│            └─ NodeInstance / EdgeInstance (SoA)        │
└────────────────────┬───────────────────────────────────┘
                     │
┌────────────────────▼───────────────────────────────────┐
│ 4. Interact SwiftUI                                    │
│            ├─ AtlasGraphView      (shell + state)      │
│            ├─ Viewport            (scale, offset)      │
│            ├─ HitTester           (grid index)         │
│            ├─ GraphLabelOverlay   (zoom-aware text)    │
│            └─ AtlasLoadingOrbit   (reused)             │
└────────────────────────────────────────────────────────┘
```

Three architectural points worth highlighting:

- **Labels stay in SwiftUI.** Metal handles nodes + edges only. Label count peaks in the hundreds (zoom ≥ 1.8), within SwiftUI's comfortable budget. Keeping CoreText / CJK fallback in SwiftUI avoids font atlas generation in Metal.
- **`Viewport` is the single source of truth for zoom/pan.** It's a SwiftUI `ObservableObject`; both `GraphMetalView` (via shader uniforms) and `GraphLabelOverlay` (via `screenFromLayout`) read from it.
- **The physics public API is preserved verbatim.** `AtlasFullMode`, `MemoryStore.engine`, `pinnedByDrag`, `selectedNodeId` binding, the loading-orbit / reveal / edges-trace state machine — none of these change.

## Components

### 2.1 `LiveLayoutEngine` (rewrite internals; same public API)

```swift
@MainActor final class LiveLayoutEngine: ObservableObject {
    @Published private(set) var positions: [UUID: SIMD2<Float>]    // changed: was CGPoint
    @Published private(set) var pinnedByDrag: Set<UUID>

    func setData(nodes: [MemoryNode], edges: [MemoryEdge])
    func start() / stop() / seed(positions:)
    func pin(_:at:) / unpin(_:) / beginDrag(_:) / endDrag()
    func updateDragPosition(_:to:)
}
```

Internal changes:

- Replace O(N²) repulsion with `BarnesHutQuadtree.repulsiveForce(at:theta:k:)`, `theta = 0.8`.
- Retune for organic clusters: `springLength = 35`, `repulsion = 1500`, `springStiffness = 0.06 / sqrt(degree)` (degree-aware damping prevents hub oscillation).
- Replace constant center pull with degree-weighted pull: `centerPull(node) = 0.0006 * sqrt(degree)`. Hubs sink to centre; leaves drift outward.
- Drop the hard `bounds` rectangle; rely on the weak centre pull to prevent disconnected components from running away.
- Drop `baselineAlpha` (continuous breathing). Keep `burstAlpha = 0.4` and `alphaDecay = 0.92` after `setData`, drag, pin/unpin.
- Drop `largeGraphThreshold` special-casing; Barnes-Hut makes the large path obsolete.
- Storage migrated from `[UUID: CGPoint]` to `[UUID: SIMD2<Float>]` so Metal buffer fills are memcpy-style; conversion helpers for CGPoint-typed call sites stay where needed.
- After each tick, NaN/Inf scan: replace bad components with zero and log; one bad node mustn't poison subsequent quadtree builds.
- New `warmup(iterations: Int = 200)` method: synchronously runs N high-alpha ticks before returning, giving the seed call site a "good enough" layout to display immediately. Subsumes the role of the deleted `ForceDirectedLayout` one-shot.

### 2.2 `BarnesHutQuadtree` (new)

```swift
struct BarnesHutQuadtree {
    init(positions: [SIMD2<Float>], bounds: SIMD4<Float>)
    func repulsiveForce(at: SIMD2<Float>, theta: Float, k: Float) -> SIMD2<Float>
}
```

Pure struct, no side effects, separately unit-testable. Bounds are computed from the position cloud at construction; the tree is rebuilt every tick (cheaper than incremental update at this scale, and simpler).

### 2.3 `Viewport` (new)

```swift
@MainActor final class Viewport: ObservableObject {
    @Published var scale: CGFloat   = 1.0    // clamped [0.2, 4.0]
    @Published var offset: CGPoint  = .zero  // layout space

    func zoom(by factor: CGFloat, around screen: CGPoint, in viewport: CGSize)
    func pan(by delta: CGSize)
    func fit(positions: [SIMD2<Float>], viewport: CGSize, padding: CGFloat = 60)

    func screenFromLayout(_ p: SIMD2<Float>, viewport: CGSize) -> CGPoint
    func layoutFromScreen(_ p: CGPoint,    viewport: CGSize) -> SIMD2<Float>
    func uniforms(viewport: CGSize) -> ViewportUniforms
}
```

`zoom(by:around:in:)` keeps the screen-anchor point pixel-stable across the zoom step:

```swift
let layoutBefore = layoutFromScreen(screen, viewport: viewport)
scale = (scale * factor).clamped(to: 0.2 ... 4.0)
let layoutAfter = layoutFromScreen(screen, viewport: viewport)
offset += SIMD2((layoutBefore - layoutAfter))
```

### 2.4 `GraphRenderer` (new, `Sources/Atlas/Metal/GraphRenderer.swift`)

```swift
final class GraphRenderer: NSObject, MTKViewDelegate {
    init(device: MTLDevice) throws

    var positions: [UUID: SIMD2<Float>]
    var nodes: [MemoryNode]
    var edges: [MemoryEdge]
    var focusedId: UUID?
    var neighbours: Set<UUID>
    var dimmed: Set<UUID>
    var degrees: [UUID: Int]
    var viewportUniforms: ViewportUniforms
    var revealProgress: Float
    var edgesOpacity: Float

    func draw(in view: MTKView)
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize)
}
```

Two pipelines in `Sources/Atlas/Metal/Shaders.metal`:

- **edge** — line-list primitive. Vertex reads `EdgeInstance{from, to, alpha}`, applies viewport transform. Fragment: foreground gray × alpha. Line width is screen-space 0.5 pt (does not scale with zoom; matches Obsidian).
- **node** — instanced quad. Vertex reads `NodeInstance{pos, radius, alpha, colorIdx}`, emits a quad sized `screenRadius = clamp(radius * scale, 1.2, 60)`. Fragment uses SDF for antialiased circle edge. Below `screenRadius = 1.2 pt` the SDF degenerates to a solid disk to avoid aliasing.

Buffer strategy:

- `NodeInstance.pos` rewritten every frame (30 Hz physics ticks publish positions).
- `NodeInstance.radius`, `colorIdx` rewritten only on `degrees` / `nodes` change.
- `focusedId`, `dimmed`, `revealProgress`, `edgesOpacity` are uniforms — no buffer rebuild.

### 2.5 `GraphMetalView` (new, NSViewRepresentable)

```swift
struct GraphMetalView: NSViewRepresentable {
    @ObservedObject var store: MemoryStore
    @ObservedObject var viewport: Viewport
    let focusedId: UUID?
    let dimmed: Set<UUID>
    let degrees: [UUID: Int]
    let revealProgress: Double
    let edgesOpacity: Double
    let onMouseDown:  (CGPoint) -> Void
    let onMouseMoved: (CGPoint) -> Void
    let onDrag:       (CGPoint, DragPhase) -> Void
    let onScroll:     (CGFloat, CGPoint) -> Void
    let onMagnify:    (CGFloat, CGPoint) -> Void
}
```

`makeNSView` wraps an `MTKView` inside a host `NSView` that overrides `scrollWheel(with:)`, `magnify(with:)`, `mouseDown`, `mouseDragged`, `mouseUp`, and uses an `NSTrackingArea` for hover. Events emit screen-space `CGPoint`; `AtlasGraphView` converts via `Viewport`.

If `MTLCreateSystemDefaultDevice()` is nil (VM, unsupported GPU), `makeNSView` returns a plain `NSView` with a centered "Graph rendering unavailable" text. No fallback to a SwiftUI Canvas — maintaining two render paths doubles the module's complexity.

### 2.6 `HitTester` (new)

```swift
struct HitTester {
    init(positions: [UUID: SIMD2<Float>], radii: [UUID: Float], cellSize: Float = 50)
    func node(at layoutPoint: SIMD2<Float>) -> UUID?
}
```

Uniform grid; query inspects the target cell + 8 neighbours and returns the nearest node within its radius. `AtlasGraphView` rebuilds the tester whenever `positions` shape changes (i.e. nodes added/removed), not every physics tick — at 30 Hz position drift the grid stays valid because nodes don't move enough to cross a 50 pt cell.

### 2.7 `GraphLabelOverlay` (new, SwiftUI)

```swift
struct GraphLabelOverlay: View {
    let positions: [UUID: SIMD2<Float>]
    let nodes: [MemoryNode]
    let degrees: [UUID: Int]
    let focusedId: UUID?
    let neighbours: Set<UUID>
    @ObservedObject var viewport: Viewport
    let viewportSize: CGSize
}
```

Per-node label visibility:

- `viewport.scale < 0.6` → no labels.
- `0.6 ≤ scale < 1.0` → focused id only.
- `1.0 ≤ scale < 1.8` → degree ≥ 5 ∪ {focused} ∪ neighbours.
- `scale ≥ 1.8` → all nodes.

Font size: `9 + log2(degree + 1)` pt (8 pt floor for isolates, ~14 pt for top hubs). Opacity faded in over a 0.2-zoom window across each threshold to avoid pop-in.

### 2.8 `AtlasGraphView` (rewritten — shell + state distribution)

Holds `@StateObject Viewport`, `@State hoveredNodeId`, `@State hitTester`, `@State cachedNodeDegrees`. Layout:

```
ZStack {
    GraphMetalView(...)       // Metal nodes + edges
    GraphLabelOverlay(...)    // SwiftUI labels
    if showLoadingIndicator { AtlasLoadingOrbit(...) }
}
```

- `.onAppear`: `viewport.fit(positions:viewport:)`.
- `.onChange(of: store.nodes)` / `.onChange(of: store.edges)`: rebuild `degrees`, `neighboursIndex`, `HitTester`.
- Event handlers convert screen-space callbacks from `GraphMetalView` to layout space and dispatch to either `engine` (drag) or `viewport` (pan/zoom) or `selectedNodeId` (click) or `hoveredNodeId` (hover).

## Data flow

### Downstream (rescan → screen)

```
MemoryScanner → MemoryStore.nodes/.edges  @Published
                       ↓
LiveLayoutEngine.setData()  → rebuild quadtree, burst alpha
                       ↓
positions @ 30 Hz  @Published
                       ↓
AtlasGraphView observers:
    – refreshDerivedCaches (degrees, neighbours, HitTester)
      [only when nodes/edges changed]
    – pass new positions to GraphMetalView coordinator
      (renderer updates its instance buffer in place,
       setNeedsDisplay → MTKViewDelegate.draw)
    – GraphLabelOverlay re-bodies
```

Sustained 30 Hz frame budget keeps per-frame work to:
- 1 quadtree rebuild
- N force evaluations at O(log N) each
- 1 instance buffer write (pos field only)
- 1 MTL draw call per pipeline

### Upstream (user input)

| Event | Source | Result |
|---|---|---|
| scroll wheel | `MTKView.scrollWheel` (host `NSView`) | `viewport.zoom(by: exp(-Δy × k), around: cursor)`. `k = 0.01` for precise (trackpad), `0.05` for non-precise (Magic Mouse). |
| trackpad pinch | `MTKView.magnify` | `viewport.zoom(by: 1 + Δ, around: pinchCenter)`. |
| drag empty | `mouseDragged` after hit-test miss | `viewport.pan(by: delta)`. |
| drag on node | `mouseDragged` after hit-test hit | `engine.beginDrag` → `updateDragPosition(_:to: layoutFromScreen(p))`. |
| click on node | `mouseUp` short travel | `selectedNodeId = id`. |
| double click | `mouseDown(clickCount = 2)` | If pinned → unpin; else open in external editor. |
| hover | NSTrackingArea `mouseMoved` | `hoveredNodeId = hitTester.node(at: ...)`. |
| mouseExited | NSTrackingArea | `hoveredNodeId = nil`. |
| ⌘0 / toolbar "fit" | menu / button | `viewport.fit(...)` with 0.3 s easing. |

### Reveal animation (preserved)

`AtlasFullMode`'s loading → reveal → edges-trace state machine stays. The new wire-up:

- `revealProgress` (0→1) is passed as a uniform; vertex shader interpolates `mix(viewportCenter, finalPos, revealProgress)`. Same effect as `NodeView.displayPosition` today, computed on GPU.
- `edgesOpacity` (0→1) is a global multiplier in the edge fragment shader.
- `AtlasLoadingOrbit` remains a SwiftUI sibling above the Metal view.

## Performance budget

| Nodes | Physics / tick | Render / frame | Total at 30 Hz |
|---|---|---|---|
| 333 | ~25 k ops | ~700 instances, 1 draw call | < 5 % CPU |
| 2 000 | ~150 k ops | 4 k instances | < 15 % CPU |
| 10 000 | ~1 M ops | 20 k instances | < 50 % CPU |

GPU load is negligible across the range; bottleneck above 10 k is the quadtree rebuild + force sum, addressable later with a lazy-rebuild policy or Metal compute.

## Error handling

Defended only at the boundary:

- `MTLCreateSystemDefaultDevice() == nil` → fallback `NSView` with "Graph rendering unavailable" text.
- `currentDrawable == nil` (system sleep / lock transition frame) → renderer.draw early-returns; next frame recovers.
- Shader compilation failure → `init throws`; surfaced once at dev time, never in shipping builds (shaders are compiled into the metallib at build).
- Position NaN/Inf → engine post-tick scan replaces with zero and logs.
- HitTester / positions race during rebuild → HitTester is an immutable struct snapshot; readers always see a consistent version.

Not handled (YAGNI): GPU memory pressure adaptation, custom UI for an empty vault (`EmptyAtlasView` already covers it).

## Testing

| Component | Test approach |
|---|---|
| `BarnesHutQuadtree` | Golden: for 100 random layouts, force vs O(N²) naive — per-node relative error < 8 %. Edge cases: 0, 1, 2, 4-coincident nodes. |
| `Viewport` | Round-trip `layoutFromScreen(screenFromLayout(p))` ≈ p (eps < 0.01 pt); anchor invariance: after `zoom(by:around:)`, the anchor screen point maps to the same layout point ± 0.5 pt. |
| `HitTester` | 100 nodes random, 200 queries vs brute-force O(N) reference. |
| `LiveLayoutEngine` public API | `setData` then 30 ticks: total displacement decays to < 1 pt. `pin` fixes position. `pinnedByDrag` set behaviour. |
| `GraphRenderer` | Smoke: fake `MTLDevice` mock to check instance buffer layout matches shader struct alignment. No pixel snapshots. |
| `GraphMetalView`, `GraphLabelOverlay`, `AtlasGraphView` | Manual integration test against fixtures; no unit tests. |

Fixtures:

- `Tests/Fixtures/graph-fixture-333.json` — anonymised snapshot of the current vault.
- `Tests/Fixtures/graph-fixture-10k.json` — synthetic, power-law degree distribution, perf benchmark target only.

## Risks

| Risk | Likelihood | Mitigation |
|---|---|---|
| `NSViewRepresentable` swallows parent SwiftUI animations | Medium | Reveal goes through uniforms (not SwiftUI animation); loading orbit is an independent SwiftUI sibling, not parented to Metal. |
| Trackpad vs Magic Mouse scroll-delta magnitudes differ wildly | High | `event.hasPreciseScrollingDeltas` switch; fit button as fallback. |
| Barnes-Hut oscillation under extreme hub degree (> 500) | Medium | `springStiffness = base / sqrt(degree)` damping; freeze tick when `alpha < 0.05` and no drag. |
| Metal SDF circles alias below 1.2 pt screen radius | High | Clamp screen radius to [1.2, 60]; fall back to solid disk below threshold. |
| 10 k quadtree rebuild every tick too slow | Low | Lazy: skip rebuild when `alpha < 0.01` and no drag, reuse previous tree. |
| Reveal animation timing skews across SwiftUI/Metal boundary | Medium | `revealProgress` driven by SwiftUI `Animation.timingCurve`; renderer reads latest value per frame; emit `revealCompleted` boolean back to `AtlasFullMode`. |
| Accessibility regression (MTKView opaque to VoiceOver) | Low | Overlay transparent accessibility group exposing visible nodes as `.button` with `node.displayName`. Net neutral / positive vs current `NodeView` (which has no a11y). |

## Files touched

New:

- `Sources/Atlas/Graph/BarnesHutQuadtree.swift`
- `Sources/Atlas/Metal/GraphRenderer.swift`
- `Sources/Atlas/Metal/GraphMetalView.swift`
- `Sources/Atlas/Metal/Shaders.metal`
- `Sources/Atlas/Metal/MetalTypes.swift` (NodeInstance, EdgeInstance, ViewportUniforms)
- `Sources/Atlas/UI/Viewport.swift`
- `Sources/Atlas/UI/HitTester.swift`
- `Sources/Atlas/UI/GraphLabelOverlay.swift`
- `Tests/AtlasTests/BarnesHutQuadtreeTests.swift`
- `Tests/AtlasTests/ViewportTests.swift`
- `Tests/AtlasTests/HitTesterTests.swift`
- `Tests/AtlasTests/LiveLayoutEngineTests.swift`
- `Tests/Fixtures/graph-fixture-333.json`
- `Tests/Fixtures/graph-fixture-10k.json`

Rewritten:

- `Sources/Atlas/UI/AtlasGraphView.swift` — shell + state distribution only.
- `Sources/Atlas/Graph/LiveLayoutEngine.swift` — Barnes-Hut + parameter retune; public API unchanged.

Deleted:

- `Sources/Atlas/UI/NodeView.swift`
- `Sources/Atlas/UI/EdgeRenderer.swift`
- `Sources/Atlas/Graph/ForceDirectedLayout.swift` — replaced by `LiveLayoutEngine.warmup(iterations:)`. Callers updated:
  - `MemoryStore` first-scan path: `engine.setData(nodes, edges); engine.warmup(iterations: 200)`.
  - `MemoryStore` demo-seed path: same pattern with the demo dataset.
- `Tests/AtlasTests/ForceDirectedLayoutTests.swift` — migrated to `LiveLayoutEngineTests.warmup_*` cases covering the same invariants (deterministic-ish output bounds, non-collapsed positions).

Touched (small edits):

- `Sources/Atlas/Memory/MemoryStore.swift` — two `ForceDirectedLayout.compute(...)` call sites swap to the `setData + warmup` pattern above.
- `Sources/Atlas/UI/AtlasFullMode.swift` — two stale comments mentioning `EdgeRenderer` updated to reference `GraphRenderer.edgesOpacity` uniform. State machine itself unchanged.

Unchanged:

- `Sources/Atlas/Memory/MemoryNode.swift`, `MemoryEdge.swift`, `MemoryParser.swift`, `MemoryScanner.swift`, `MemorySource.swift`
- `Sources/Atlas/UI/AtlasDetailPanel.swift`, `AtlasFilterState.swift`, `AtlasProjectSidebar.swift`, `AtlasToolbar.swift`, `EmptyAtlasView.swift`
- `Sources/Atlas/Modes/*`
- `Sources/Atlas/UI/AtlasFullModeContainer.swift`
- `Sources/Atlas/Graph/EdgeBuilder.swift`, `LayoutPersistence.swift`
- `Sources/Atlas/Embedding/*`

## Out of scope (for follow-ups)

- Source-coloured nodes.
- Differentiated similarity vs explicit edge rendering.
- Settings panel for graph tuning.
- Multi-select / box-select / context menu.
- Automatic community grouping or label collision avoidance.
- Live "breathing" idle animation.
