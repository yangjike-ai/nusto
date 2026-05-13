# Memory Graph Redesign Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rebuild the Atlas memory graph to match Obsidian's relationship graph visually and interactively (pan + zoom, organic clusters, always-on edge web, sqrt node sizing, zoom-aware labels, purple focus), with a Metal-based rendering pipeline that scales to tens of thousands of nodes.

**Architecture:** Four layers — data (`MemoryStore`, unchanged), physics (`LiveLayoutEngine` keeps its public API but swaps O(N²) repulsion for Barnes-Hut O(N log N)), rendering (`GraphMetalView` wrapping `MTKView`, single `GraphRenderer` with instanced quads + line list), interaction (SwiftUI `AtlasGraphView` shell + `Viewport` + `HitTester` + `GraphLabelOverlay`). Labels stay in SwiftUI (sparse, CJK-friendly); nodes/edges live in Metal (dense, GPU-bound).

**Tech Stack:** Swift, SwiftUI, Metal, MetalKit, XCTest. macOS 13+ (Package.swift platform target).

**Spec:** `docs/superpowers/specs/2026-05-13-memory-graph-redesign-design.md`

---

## File Plan

**New (Sources):**
- `Sources/Atlas/Graph/BarnesHutQuadtree.swift` — pure spatial-index struct.
- `Sources/Atlas/UI/Viewport.swift` — `ObservableObject` for pan/zoom state + screen↔layout transforms.
- `Sources/Atlas/UI/HitTester.swift` — pure grid index for mouse → node lookup.
- `Sources/Atlas/UI/GraphLabelOverlay.swift` — SwiftUI text overlay with zoom-threshold visibility.
- `Sources/Atlas/Metal/MetalTypes.swift` — `NodeInstance`, `EdgeInstance`, `ViewportUniforms` C-compatible structs.
- `Sources/Atlas/Metal/Shaders.metal` — Metal vertex + fragment shaders for edges (line list) and nodes (instanced SDF quads).
- `Sources/Atlas/Metal/GraphRenderer.swift` — `MTKViewDelegate` owning pipelines + per-frame draw.
- `Sources/Atlas/Metal/GraphMetalView.swift` — `NSViewRepresentable` wrapping `MTKView` with event forwarding.

**New (Tests):**
- `Tests/AtlasTests/BarnesHutQuadtreeTests.swift`
- `Tests/AtlasTests/ViewportTests.swift`
- `Tests/AtlasTests/HitTesterTests.swift`
- `Tests/AtlasTests/GraphLabelVisibilityTests.swift`

**Rewritten:**
- `Sources/Atlas/Graph/LiveLayoutEngine.swift` — Barnes-Hut + new parameters + NaN sweep + `warmup` static func; public API unchanged.
- `Sources/Atlas/UI/AtlasGraphView.swift` — shell that wires `GraphMetalView` + `GraphLabelOverlay` + `Viewport` + `HitTester`.

**Touched (small edits):**
- `Sources/Atlas/Memory/MemoryStore.swift` — replace `ForceDirectedLayout.compute(...)` call sites with `LiveLayoutEngine.warmup(...)`.
- `Sources/Atlas/UI/AtlasFullMode.swift` — two stale `EdgeRenderer` comments updated; behaviour unchanged.
- `Sources/Atlas/UI/AtlasToolbar.swift` — add "Fit to view" button.
- `Tests/AtlasTests/LiveLayoutEngineTests.swift` — extended with `testWarmup_*` cases.

**Deleted:**
- `Sources/Atlas/UI/NodeView.swift`
- `Sources/Atlas/UI/EdgeRenderer.swift`
- `Sources/Atlas/Graph/ForceDirectedLayout.swift`
- `Tests/AtlasTests/ForceDirectedLayoutTests.swift`

---

## Pre-flight

- [ ] **Step 0.1: Verify clean tree + correct branch**

```bash
cd /Users/quying/work/worktree_path/nusto
git status
git log --oneline -3
```

Expected: working tree clean; HEAD = `1e3bd45 docs(atlas): spec memory-graph redesign (Obsidian-style)` or descendant.

- [ ] **Step 0.2: Baseline build + tests pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test 2>&1 | tail -30
```

Expected: `** TEST SUCCEEDED **`. If not, stop — pre-existing failures must be fixed before proceeding.

- [ ] **Step 0.3: Record this is a R2 (Metal) implementation in commit messages**

All commits in this plan should use prefix `feat(atlas-graph):` or `refactor(atlas-graph):`. The brainstorm spec is the source of truth for design questions — do not re-litigate.

---

## Task 1: `BarnesHutQuadtree` — spatial index for O(N log N) repulsion

**Files:**
- Create: `Sources/Atlas/Graph/BarnesHutQuadtree.swift`
- Create: `Tests/AtlasTests/BarnesHutQuadtreeTests.swift`

- [ ] **Step 1.1: Write the failing test (golden vs naive)**

`Tests/AtlasTests/BarnesHutQuadtreeTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
import simd
@testable import Nusto

final class BarnesHutQuadtreeTests: XCTestCase {

    /// Naive O(N²) reference. Same Coulomb-like 1/r² law as the engine.
    private func naiveForce(at p: SIMD2<Float>,
                            others: [SIMD2<Float>],
                            k: Float) -> SIMD2<Float> {
        var f = SIMD2<Float>(0, 0)
        for o in others where any(o .!= p) {
            let d = p - o
            let r2 = max(0.01, simd_length_squared(d))
            f += (d / sqrt(r2)) * (k / r2)
        }
        return f
    }

    func test_zeroPoints_returnsZeroForce() {
        let tree = BarnesHutQuadtree(positions: [], bounds: SIMD4(0, 0, 100, 100))
        let f = tree.repulsiveForce(at: SIMD2(50, 50), theta: 0.8, k: 1500)
        XCTAssertEqual(f.x, 0, accuracy: 1e-6)
        XCTAssertEqual(f.y, 0, accuracy: 1e-6)
    }

    func test_singlePoint_returnsZeroForceWhenSelf() {
        let p = SIMD2<Float>(50, 50)
        let tree = BarnesHutQuadtree(positions: [p], bounds: SIMD4(0, 0, 100, 100))
        let f = tree.repulsiveForce(at: p, theta: 0.8, k: 1500)
        XCTAssertEqual(f.x, 0, accuracy: 1e-6)
        XCTAssertEqual(f.y, 0, accuracy: 1e-6)
    }

    func test_twoPoints_pushesApart() {
        let a = SIMD2<Float>(40, 50), b = SIMD2<Float>(60, 50)
        let tree = BarnesHutQuadtree(positions: [a, b], bounds: SIMD4(0, 0, 100, 100))
        let fa = tree.repulsiveForce(at: a, theta: 0.8, k: 1500)
        XCTAssertLessThan(fa.x, 0, "Left point should feel force pushing left")
        XCTAssertEqual(fa.y, 0, accuracy: 0.1)
    }

    func test_random100Nodes_matchesNaiveWithinTolerance() {
        var rng = SystemRandomNumberGenerator()
        let positions: [SIMD2<Float>] = (0..<100).map { _ in
            SIMD2<Float>(.random(in: 0...500, using: &rng),
                         .random(in: 0...500, using: &rng))
        }
        let tree = BarnesHutQuadtree(positions: positions,
                                     bounds: SIMD4(-10, -10, 510, 510))
        for p in positions {
            let approx = tree.repulsiveForce(at: p, theta: 0.8, k: 1500)
            let truth  = naiveForce(at: p, others: positions, k: 1500)
            let magTruth = simd_length(truth)
            guard magTruth > 0.01 else { continue }
            let err = simd_length(approx - truth) / magTruth
            XCTAssertLessThan(err, 0.08,
                "Barnes-Hut relative error \(err) > 8% at \(p)")
        }
    }

    func test_fourCoincidentPoints_doesNotCrash() {
        let p = SIMD2<Float>(50, 50)
        let positions = [p, p, p, p]
        let tree = BarnesHutQuadtree(positions: positions,
                                     bounds: SIMD4(0, 0, 100, 100))
        _ = tree.repulsiveForce(at: SIMD2(10, 10), theta: 0.8, k: 1500)
    }
}
```

- [ ] **Step 1.2: Run tests, verify they fail**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' \
  -only-testing:NustoTests/BarnesHutQuadtreeTests test 2>&1 | tail -20
```

Expected: build failure ("Cannot find 'BarnesHutQuadtree' in scope").

- [ ] **Step 1.3: Implement the quadtree**

`Sources/Atlas/Graph/BarnesHutQuadtree.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import Foundation
import simd

/// Barnes-Hut quadtree for approximating O(N²) repulsive forces in
/// O(N log N) by clumping distant points into their centre of mass.
///
/// `theta` is the Barnes-Hut opening criterion. If the cell width / the
/// distance to the query point < theta, we treat the cell as a single
/// pseudo-particle at its centre of mass. theta = 0 is exact (naive);
/// theta = 1 is aggressive. We use 0.8 (matches d3-force / Gephi).
struct BarnesHutQuadtree {
    private struct Node {
        var bounds: SIMD4<Float>   // minX, minY, maxX, maxY
        var com: SIMD2<Float>      // centre of mass
        var mass: Float            // == point count (uniform weight)
        var children: [Int]        // 4 ints into nodes[]; empty == leaf
        var leafPoint: SIMD2<Float>?
        init(bounds: SIMD4<Float>) {
            self.bounds = bounds
            self.com = SIMD2(0, 0)
            self.mass = 0
            self.children = []
            self.leafPoint = nil
        }
    }

    private var nodes: [Node] = []

    init(positions: [SIMD2<Float>], bounds: SIMD4<Float>) {
        guard !positions.isEmpty else { return }
        nodes.reserveCapacity(positions.count * 2)
        nodes.append(Node(bounds: bounds))
        for p in positions {
            insert(p, into: 0, depth: 0)
        }
    }

    private mutating func insert(_ p: SIMD2<Float>, into idx: Int, depth: Int) {
        // Coalesce mass + COM as we descend.
        let n = nodes[idx]
        let newMass = n.mass + 1
        let newCom  = (n.com * n.mass + p) / newMass
        nodes[idx].mass = newMass
        nodes[idx].com  = newCom

        if depth > 32 {
            // Coincident points: stop subdividing to keep recursion bounded.
            return
        }

        if nodes[idx].children.isEmpty {
            // Leaf.
            if nodes[idx].leafPoint == nil {
                nodes[idx].leafPoint = p
                return
            }
            // Convert leaf → internal: subdivide and re-insert the old
            // point alongside the new one.
            let old = nodes[idx].leafPoint!
            nodes[idx].leafPoint = nil
            subdivide(idx)
            insert(old, into: childIndex(of: idx, for: old), depth: depth + 1)
            insert(p,   into: childIndex(of: idx, for: p),   depth: depth + 1)
        } else {
            insert(p, into: childIndex(of: idx, for: p), depth: depth + 1)
        }
    }

    private mutating func subdivide(_ idx: Int) {
        let b = nodes[idx].bounds
        let cx = (b.x + b.z) * 0.5
        let cy = (b.y + b.w) * 0.5
        let quads: [SIMD4<Float>] = [
            SIMD4(b.x, b.y, cx,  cy ),   // 0: top-left
            SIMD4(cx,  b.y, b.z, cy ),   // 1: top-right
            SIMD4(b.x, cy,  cx,  b.w),   // 2: bottom-left
            SIMD4(cx,  cy,  b.z, b.w),   // 3: bottom-right
        ]
        var ids: [Int] = []
        for q in quads {
            nodes.append(Node(bounds: q))
            ids.append(nodes.count - 1)
        }
        nodes[idx].children = ids
    }

    private func childIndex(of parent: Int, for p: SIMD2<Float>) -> Int {
        let b = nodes[parent].bounds
        let cx = (b.x + b.z) * 0.5
        let cy = (b.y + b.w) * 0.5
        let right = p.x >= cx
        let bottom = p.y >= cy
        let local = (bottom ? 2 : 0) + (right ? 1 : 0)
        return nodes[parent].children[local]
    }

    /// Coulomb-like repulsion: F = k / r² along direction from `other` to
    /// `at`. We aggregate distant clusters via Barnes-Hut.
    func repulsiveForce(at p: SIMD2<Float>, theta: Float, k: Float) -> SIMD2<Float> {
        guard !nodes.isEmpty else { return SIMD2(0, 0) }
        var force = SIMD2<Float>(0, 0)
        accumulate(at: p, from: 0, theta: theta, k: k, force: &force)
        return force
    }

    private func accumulate(at p: SIMD2<Float>,
                            from idx: Int,
                            theta: Float,
                            k: Float,
                            force: inout SIMD2<Float>) {
        let n = nodes[idx]
        if n.mass < 1e-6 { return }

        if n.children.isEmpty {
            // Leaf with at most one point (or coalesced coincident pile).
            guard let leaf = n.leafPoint else { return }
            let d = p - leaf
            let r2 = simd_length_squared(d)
            if r2 < 1e-4 { return }  // self
            let r = sqrt(r2)
            force += (d / r) * (k * n.mass / r2)
            return
        }

        let d = p - n.com
        let r2 = max(1e-4, simd_length_squared(d))
        let r = sqrt(r2)
        let s = max(n.bounds.z - n.bounds.x, n.bounds.w - n.bounds.y)

        if s / r < theta {
            // Far enough: aggregate.
            force += (d / r) * (k * n.mass / r2)
        } else {
            for c in n.children { accumulate(at: p, from: c, theta: theta, k: k, force: &force) }
        }
    }
}
```

- [ ] **Step 1.4: Run tests, verify they pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' \
  -only-testing:NustoTests/BarnesHutQuadtreeTests test 2>&1 | tail -15
```

Expected: all 5 tests pass.

- [ ] **Step 1.5: Commit**

```bash
git add Sources/Atlas/Graph/BarnesHutQuadtree.swift \
        Tests/AtlasTests/BarnesHutQuadtreeTests.swift
git commit -m "feat(atlas-graph): Barnes-Hut quadtree for O(N log N) repulsion

Pure struct, golden-tested against O(N²) naive within 8% relative error
at theta=0.8. Handles coincident-point pathologies via depth cap.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>"
```

---

## Task 2: `Viewport` — pan/zoom state + transforms

**Files:**
- Create: `Sources/Atlas/UI/Viewport.swift`
- Create: `Tests/AtlasTests/ViewportTests.swift`

- [ ] **Step 2.1: Write the failing test**

`Tests/AtlasTests/ViewportTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
import simd
@testable import Nusto

@MainActor
final class ViewportTests: XCTestCase {

    private let viewportSize = CGSize(width: 800, height: 600)

    func test_identityRoundTrip_returnsSamePoint() {
        let vp = Viewport()
        let layout = SIMD2<Float>(120, 240)
        let screen = vp.screenFromLayout(layout, viewport: viewportSize)
        let back   = vp.layoutFromScreen(screen, viewport: viewportSize)
        XCTAssertEqual(back.x, layout.x, accuracy: 0.01)
        XCTAssertEqual(back.y, layout.y, accuracy: 0.01)
    }

    func test_zoomRoundTrip_returnsSamePoint() {
        let vp = Viewport()
        vp.scale = 2.4
        vp.offset = CGPoint(x: 50, y: -30)
        let layout = SIMD2<Float>(120, 240)
        let screen = vp.screenFromLayout(layout, viewport: viewportSize)
        let back   = vp.layoutFromScreen(screen, viewport: viewportSize)
        XCTAssertEqual(back.x, layout.x, accuracy: 0.01)
        XCTAssertEqual(back.y, layout.y, accuracy: 0.01)
    }

    func test_zoomAroundAnchor_keepsAnchorScreenPointStable() {
        let vp = Viewport()
        let anchor = CGPoint(x: 100, y: 200)
        let layoutBefore = vp.layoutFromScreen(anchor, viewport: viewportSize)
        vp.zoom(by: 1.5, around: anchor, in: viewportSize)
        let layoutAfter = vp.layoutFromScreen(anchor, viewport: viewportSize)
        XCTAssertEqual(layoutBefore.x, layoutAfter.x, accuracy: 0.5)
        XCTAssertEqual(layoutBefore.y, layoutAfter.y, accuracy: 0.5)
    }

    func test_zoomClamps_toMaxScale() {
        let vp = Viewport()
        vp.zoom(by: 100, around: CGPoint(x: 400, y: 300), in: viewportSize)
        XCTAssertEqual(vp.scale, 4.0, accuracy: 1e-6)
    }

    func test_zoomClamps_toMinScale() {
        let vp = Viewport()
        vp.zoom(by: 0.001, around: CGPoint(x: 400, y: 300), in: viewportSize)
        XCTAssertEqual(vp.scale, 0.2, accuracy: 1e-6)
    }

    func test_fit_centersPositions() {
        let vp = Viewport()
        let positions: [SIMD2<Float>] = [
            SIMD2(-100, -100), SIMD2(100, 100)
        ]
        vp.fit(positions: positions, viewport: viewportSize, padding: 60)
        // After fit, the centre of the position cloud (0, 0 in layout)
        // should map to the centre of the viewport (400, 300).
        let center = vp.screenFromLayout(SIMD2(0, 0), viewport: viewportSize)
        XCTAssertEqual(center.x, 400, accuracy: 0.5)
        XCTAssertEqual(center.y, 300, accuracy: 0.5)
    }
}
```

- [ ] **Step 2.2: Verify fails**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' \
  -only-testing:NustoTests/ViewportTests test 2>&1 | tail -10
```

Expected: build fails ("Cannot find type 'Viewport' in scope").

- [ ] **Step 2.3: Implement `Viewport`**

`Sources/Atlas/UI/Viewport.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import Foundation
import SwiftUI
import simd

/// Shared pan/zoom state for the graph view. SwiftUI observers (overlay)
/// and the Metal renderer (via uniforms) both read from this.
///
/// Layout space is the engine's coordinate system (free-floating; the
/// engine clamps to nothing). Screen space is the viewport in points,
/// origin top-left. Convention:
///
///     screen = (layout - layoutCenter) * scale + viewportCenter + offset * scale
///
/// where `layoutCenter` is the offset's "what we're looking at" anchor.
/// We collapse `layoutCenter` into `offset` so there's one knob.
@MainActor
final class Viewport: ObservableObject {
    @Published var scale: CGFloat = 1.0
    @Published var offset: CGPoint = .zero

    static let minScale: CGFloat = 0.2
    static let maxScale: CGFloat = 4.0

    /// Map layout → screen.
    func screenFromLayout(_ p: SIMD2<Float>, viewport: CGSize) -> CGPoint {
        let center = SIMD2<Float>(Float(viewport.width / 2), Float(viewport.height / 2))
        let scaled = SIMD2<Float>(Float(scale), Float(scale))
        let off = SIMD2<Float>(Float(offset.x), Float(offset.y))
        let screen = p * scaled + center + off
        return CGPoint(x: CGFloat(screen.x), y: CGFloat(screen.y))
    }

    /// Map screen → layout.
    func layoutFromScreen(_ p: CGPoint, viewport: CGSize) -> SIMD2<Float> {
        let s = max(CGFloat(1e-6), scale)
        let lx = Float((p.x - viewport.width / 2 - offset.x) / s)
        let ly = Float((p.y - viewport.height / 2 - offset.y) / s)
        return SIMD2<Float>(lx, ly)
    }

    /// Zoom around a screen-space anchor. The anchor pixel stays put.
    func zoom(by factor: CGFloat, around screenAnchor: CGPoint, in viewport: CGSize) {
        let layoutBefore = layoutFromScreen(screenAnchor, viewport: viewport)
        let newScale = (scale * factor).clamped(to: Self.minScale ... Self.maxScale)
        let oldScale = scale
        scale = newScale
        let layoutAfter = layoutFromScreen(screenAnchor, viewport: viewport)
        // offset adjustment so that layoutAfter == layoutBefore at the
        // same screen anchor. Derivation: solve for new offset.
        offset.x += CGFloat(layoutBefore.x - layoutAfter.x) * newScale
        offset.y += CGFloat(layoutBefore.y - layoutAfter.y) * newScale
        _ = oldScale  // silence unused; kept for readability of the derivation.
    }

    /// Pan by a screen-space delta.
    func pan(by delta: CGSize) {
        offset.x += delta.width
        offset.y += delta.height
    }

    /// Reset to fit-to-view: scale to cover the position bbox with `padding`,
    /// recenter on the bbox centroid.
    func fit(positions: [SIMD2<Float>], viewport: CGSize, padding: CGFloat = 60) {
        guard !positions.isEmpty,
              viewport.width > 2 * padding,
              viewport.height > 2 * padding else {
            scale = 1
            offset = .zero
            return
        }
        let xs = positions.map(\.x), ys = positions.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(),
              let minY = ys.min(), let maxY = ys.max() else { return }
        let w = CGFloat(maxX - minX), h = CGFloat(maxY - minY)
        let availW = viewport.width  - 2 * padding
        let availH = viewport.height - 2 * padding
        let sx = w > 0 ? availW / w : 1
        let sy = h > 0 ? availH / h : 1
        let s = min(sx, sy).clamped(to: Self.minScale ... Self.maxScale)
        scale = s
        // Layout centre of bbox, in layout space.
        let cx = CGFloat((minX + maxX) / 2)
        let cy = CGFloat((minY + maxY) / 2)
        // Offset such that this centre maps to the viewport centre.
        offset = CGPoint(x: -cx * s, y: -cy * s)
    }

    /// Renderer-side uniform payload (also defined in MetalTypes.swift; this
    /// mirror keeps the SwiftUI side type-clean).
    func uniforms(viewport: CGSize) -> (origin: SIMD2<Float>, scale: Float) {
        // Combine viewport-centre + offset into a single layout-origin
        // expressed in screen pixels.
        let originX = Float(viewport.width / 2 + offset.x)
        let originY = Float(viewport.height / 2 + offset.y)
        return (origin: SIMD2(originX, originY), scale: Float(scale))
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
```

- [ ] **Step 2.4: Run tests, verify pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' \
  -only-testing:NustoTests/ViewportTests test 2>&1 | tail -10
```

Expected: all 6 tests pass.

- [ ] **Step 2.5: Commit**

```bash
git add Sources/Atlas/UI/Viewport.swift Tests/AtlasTests/ViewportTests.swift
git commit -m "feat(atlas-graph): Viewport — pan/zoom state with anchor-stable zoom

ObservableObject that owns scale + offset; screen↔layout transforms;
zoom-around-anchor that pins the screen-anchor pixel across the step;
fit-to-view recomputes both axes. Clamped scale 0.2…4.0.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>"
```

---

## Task 3: `HitTester` — grid index for mouse → node

**Files:**
- Create: `Sources/Atlas/UI/HitTester.swift`
- Create: `Tests/AtlasTests/HitTesterTests.swift`

- [ ] **Step 3.1: Write the failing test**

`Tests/AtlasTests/HitTesterTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
import simd
@testable import Nusto

final class HitTesterTests: XCTestCase {

    func test_empty_returnsNil() {
        let tester = HitTester(positions: [:], radii: [:])
        XCTAssertNil(tester.node(at: SIMD2<Float>(0, 0)))
    }

    func test_singleNode_hitWithinRadius() {
        let id = UUID()
        let tester = HitTester(positions: [id: SIMD2(100, 100)],
                               radii: [id: 5])
        XCTAssertEqual(tester.node(at: SIMD2(102, 101)), id)
    }

    func test_singleNode_missOutsideRadius() {
        let id = UUID()
        let tester = HitTester(positions: [id: SIMD2(100, 100)],
                               radii: [id: 5])
        XCTAssertNil(tester.node(at: SIMD2(120, 120)))
    }

    func test_random100Nodes_matchesBruteForce() {
        var rng = SystemRandomNumberGenerator()
        var positions: [UUID: SIMD2<Float>] = [:]
        var radii: [UUID: Float] = [:]
        var allIds: [UUID] = []
        for _ in 0..<100 {
            let id = UUID()
            allIds.append(id)
            positions[id] = SIMD2(.random(in: 0...500, using: &rng),
                                  .random(in: 0...500, using: &rng))
            radii[id] = .random(in: 3...8, using: &rng)
        }
        let tester = HitTester(positions: positions, radii: radii)

        func brute(_ q: SIMD2<Float>) -> UUID? {
            var best: (UUID, Float)? = nil
            for id in allIds {
                let d = simd_length(positions[id]! - q)
                if d <= radii[id]! && (best == nil || d < best!.1) {
                    best = (id, d)
                }
            }
            return best?.0
        }

        for _ in 0..<200 {
            let q = SIMD2<Float>(.random(in: 0...500, using: &rng),
                                 .random(in: 0...500, using: &rng))
            XCTAssertEqual(tester.node(at: q), brute(q))
        }
    }

    func test_overlappingNodes_returnsClosest() {
        let a = UUID(), b = UUID()
        let tester = HitTester(positions: [a: SIMD2(100, 100), b: SIMD2(108, 100)],
                               radii: [a: 10, b: 10])
        // Query at 105 is 5 away from a, 3 away from b → b wins.
        XCTAssertEqual(tester.node(at: SIMD2(105, 100)), b)
    }
}
```

- [ ] **Step 3.2: Verify fails**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' \
  -only-testing:NustoTests/HitTesterTests test 2>&1 | tail -10
```

Expected: build fails on `HitTester`.

- [ ] **Step 3.3: Implement**

`Sources/Atlas/UI/HitTester.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import Foundation
import simd

/// Uniform-grid spatial index for "what node is at this layout point?"
/// queries during mouse interaction. Built once per node-set change;
/// reused across the 30 Hz position publishes because per-tick drift is
/// well under a cell width.
struct HitTester {
    private struct Entry { let id: UUID; let pos: SIMD2<Float>; let radius: Float }

    private let cellSize: Float
    private let cells: [SIMD2<Int32>: [Entry]]

    init(positions: [UUID: SIMD2<Float>],
         radii: [UUID: Float],
         cellSize: Float = 50) {
        self.cellSize = max(1, cellSize)
        var bucket: [SIMD2<Int32>: [Entry]] = [:]
        for (id, pos) in positions {
            let r = radii[id] ?? 2
            let key = Self.cellKey(for: pos, cellSize: cellSize)
            bucket[key, default: []].append(Entry(id: id, pos: pos, radius: r))
        }
        self.cells = bucket
    }

    /// Returns the closest node whose disk contains `q`. Nil if none.
    func node(at q: SIMD2<Float>) -> UUID? {
        let center = Self.cellKey(for: q, cellSize: cellSize)
        var best: (UUID, Float)? = nil
        for dx in Int32(-1)...Int32(1) {
            for dy in Int32(-1)...Int32(1) {
                guard let entries = cells[SIMD2(center.x + dx, center.y + dy)] else { continue }
                for e in entries {
                    let d = simd_length(e.pos - q)
                    if d <= e.radius && (best == nil || d < best!.1) {
                        best = (e.id, d)
                    }
                }
            }
        }
        return best?.0
    }

    private static func cellKey(for p: SIMD2<Float>, cellSize: Float) -> SIMD2<Int32> {
        SIMD2(Int32(floor(p.x / cellSize)), Int32(floor(p.y / cellSize)))
    }
}
```

- [ ] **Step 3.4: Run tests, verify pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' \
  -only-testing:NustoTests/HitTesterTests test 2>&1 | tail -10
```

Expected: all 5 tests pass.

- [ ] **Step 3.5: Commit**

```bash
git add Sources/Atlas/UI/HitTester.swift Tests/AtlasTests/HitTesterTests.swift
git commit -m "feat(atlas-graph): HitTester — grid index for mouse→node lookup

Uniform 50pt grid; query touches 9 cells. Tested vs brute force on 100
random nodes / 200 queries; closest-disk tie-break.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>"
```

---

## Task 4: `LiveLayoutEngine` internal rewrite (Barnes-Hut + new params + NaN sweep)

**Files:**
- Modify: `Sources/Atlas/Graph/LiveLayoutEngine.swift` (full internal rewrite, public API unchanged)
- Modify: `Tests/AtlasTests/LiveLayoutEngineTests.swift` (add 2 cases)

**Public API kept intact:** `positions: [UUID: CGPoint]` (still CGPoint — we convert to SIMD2 only at the Barnes-Hut boundary; the perf delta at 10k is dominated by force compute, not type conversion), `setData`, `seed`, `pin`, `unpin`, `beginDrag`, `endDrag`, `updateDragPosition`, `start`, `stop`, `pinnedByDrag`.

- [ ] **Step 4.1: Add the new tests first (TDD)**

Open `Tests/AtlasTests/LiveLayoutEngineTests.swift` and append:

```swift
    func testSetData_converges_smallGraph() async {
        let engine = LiveLayoutEngine()
        let nodes = (0..<10).map { i in
            MemoryNode(filePath: "/n\(i).md", displayName: "n\(i)",
                       content: "", source: .userClaudeMd)
        }
        let edges: [MemoryEdge] = zip(nodes, nodes.dropFirst()).map {
            MemoryEdge(from: $0.id, to: $1.id, kind: .explicit, weight: 1)
        }
        engine.setData(nodes: nodes, edges: edges)
        engine.start()
        // Let the engine tick ~30 frames.
        try? await Task.sleep(for: .milliseconds(1100))
        engine.stop()
        // Every node has a finite, non-NaN position.
        XCTAssertEqual(engine.positions.count, nodes.count)
        for p in engine.positions.values {
            XCTAssertFalse(p.x.isNaN, "Position must not be NaN")
            XCTAssertFalse(p.y.isNaN, "Position must not be NaN")
            XCTAssertFalse(p.x.isInfinite)
            XCTAssertFalse(p.y.isInfinite)
        }
    }

    func testPin_keepsNodePositionAcrossTicks() async {
        let engine = LiveLayoutEngine()
        let nodes = (0..<3).map { i in
            MemoryNode(filePath: "/n\(i).md", displayName: "n\(i)",
                       content: "", source: .userClaudeMd)
        }
        engine.setData(nodes: nodes, edges: [])
        // Seed and pin the first node.
        let pinTarget = CGPoint(x: 500, y: 500)
        engine.seed(positions: Dictionary(uniqueKeysWithValues:
            nodes.map { ($0.id, CGPoint(x: 100, y: 100)) }))
        engine.pin(nodes[0].id, at: pinTarget)
        engine.start()
        try? await Task.sleep(for: .milliseconds(600))
        engine.stop()
        let after = engine.positions[nodes[0].id]
        XCTAssertEqual(after?.x ?? 0, pinTarget.x, accuracy: 0.001)
        XCTAssertEqual(after?.y ?? 0, pinTarget.y, accuracy: 0.001)
    }
```

Note: the existing `testSeed_setsPositions` and `testStop_endsTimer` style tests stay as-is.

- [ ] **Step 4.2: Verify the new tests fail in the right way**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' \
  -only-testing:NustoTests/LiveLayoutEngineTests test 2>&1 | tail -10
```

Expected: existing tests pass, new tests pass already (the engine works today, just on O(N²)). The new tests serve as a **regression guard** for the rewrite. If both new tests fail with the current engine, fix the test, not the engine. If they pass, proceed — you'll re-run after the rewrite to confirm no regression.

- [ ] **Step 4.3: Rewrite `LiveLayoutEngine.swift` internals**

Replace the entire body of `Sources/Atlas/Graph/LiveLayoutEngine.swift` with the version below. Public surface (method names, signatures, `@Published` properties) is unchanged from today.

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import Foundation
import simd
import Combine

/// Continuously-running force-directed layout. Owned by `MemoryStore` but
/// only ticks while the atlas overlay is on screen — `start()` from
/// `AtlasFullMode.onAppear`, `stop()` from `.onDisappear`.
///
/// Internals: Barnes-Hut O(N log N) repulsion + Hookean springs along
/// edges + degree-weighted centre pull. No baseline "breathing"; the
/// graph fully settles between data changes. Post-`setData` and drag
/// events burst alpha so visible motion is preserved when the user
/// expects it.
@MainActor
final class LiveLayoutEngine: ObservableObject {
    @Published private(set) var positions: [UUID: CGPoint] = [:]
    @Published private(set) var pinnedByDrag: Set<UUID> = []

    // MARK: Tunables (hardcoded per spec Q7)
    private let tickRate: Double = 1.0 / 30.0
    private let springLength: Float = 35
    private let baseSpringStiffness: Float = 0.06
    private let repulsion: Float = 1500
    private let damping: Float = 0.82
    /// Burst alpha applied after data changes / drag. Decays each tick.
    private let burstAlpha: Float = 0.4
    private let alphaDecay: Float = 0.92
    /// Degree-weighted centre pull coefficient: pull = base * sqrt(degree).
    /// Hubs sink, leaves drift.
    private let centerPullBase: Float = 0.0006
    /// Barnes-Hut opening criterion.
    private let theta: Float = 0.8

    // MARK: State
    private var nodes: [MemoryNode] = []
    private var edges: [MemoryEdge] = []
    private var velocities: [UUID: SIMD2<Float>] = [:]
    private var alpha: Float = 0
    private var timer: Timer?
    private var activeDragId: UUID?

    /// Pre-baked adjacency for the current edge set.
    private var adjacency: [UUID: [(UUID, Float)]] = [:]
    /// Degree per node — used both for spring damping and centre pull.
    private var degrees: [UUID: Int] = [:]

    // MARK: Public API

    func pin(_ id: UUID, at position: CGPoint) {
        positions[id] = position
        velocities[id] = .zero
        pinnedByDrag.insert(id)
        alpha = max(alpha, 0.25)
    }

    func unpin(_ id: UUID) {
        pinnedByDrag.remove(id)
        alpha = max(alpha, 0.25)
    }

    func beginDrag(_ id: UUID) { activeDragId = id }
    func endDrag() { activeDragId = nil }

    func updateDragPosition(_ id: UUID, to point: CGPoint) {
        positions[id] = point
        velocities[id] = .zero
        alpha = max(alpha, 0.3)
    }

    func start() {
        guard timer == nil else { return }
        alpha = max(alpha, burstAlpha * 0.4)
        timer = Timer.scheduledTimer(withTimeInterval: tickRate, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func seed(positions: [UUID: CGPoint]) {
        self.positions = positions
        self.velocities = positions.mapValues { _ in .zero }
    }

    func setData(nodes newNodes: [MemoryNode], edges newEdges: [MemoryEdge]) {
        let newIds = Set(newNodes.map { $0.id })
        positions = positions.filter { newIds.contains($0.key) }
        velocities = velocities.filter { newIds.contains($0.key) }

        adjacency = Self.buildAdjacency(edges: newEdges)
        degrees = adjacency.mapValues { $0.count }

        for node in newNodes where positions[node.id] == nil {
            positions[node.id] = seedPosition(for: node, in: newNodes)
            velocities[node.id] = .zero
        }
        nodes = newNodes
        edges = newEdges
        alpha = burstAlpha
    }

    /// Static, nonisolated warmup — replaces the deleted `ForceDirectedLayout`.
    /// Run on a background task; result is fed back to `seed(positions:)`.
    nonisolated static func warmup(
        nodes: [MemoryNode],
        edges: [MemoryEdge],
        iterations: Int = 200
    ) -> [UUID: CGPoint] {
        guard !nodes.isEmpty else { return [:] }
        // Initial: rough rings by project so the simulator has gradients
        // to relax instead of degenerate stacked starts.
        var pos: [UUID: SIMD2<Float>] = [:]
        let projectBuckets = Dictionary(grouping: nodes, by: { $0.projectCwd ?? "global" })
        let bucketCount = max(1, projectBuckets.count)
        var idx = 0
        for (_, group) in projectBuckets {
            let theta = (Float(idx) / Float(bucketCount)) * 2 * .pi
            let cx = cos(theta) * 250
            let cy = sin(theta) * 250
            for n in group {
                pos[n.id] = SIMD2(cx + .random(in: -80...80),
                                  cy + .random(in: -80...80))
            }
            idx += 1
        }
        var vel = pos.mapValues { _ in SIMD2<Float>(0, 0) }
        let adj = buildAdjacency(edges: edges)
        let degs = adj.mapValues { $0.count }
        let springLen: Float = 35
        let baseStiff: Float = 0.06
        let k: Float = 1500
        let damping: Float = 0.82
        let centerBase: Float = 0.0006
        let theta_: Float = 0.8

        for _ in 0..<iterations {
            let positionsArray = nodes.compactMap { pos[$0.id] }
            let bounds = computeBounds(positionsArray)
            let tree = BarnesHutQuadtree(positions: positionsArray, bounds: bounds)
            var forces: [UUID: SIMD2<Float>] = [:]
            for n in nodes {
                guard let p = pos[n.id] else { continue }
                var f = tree.repulsiveForce(at: p, theta: theta_, k: k)
                // Springs.
                for (other, weight) in adj[n.id] ?? [] {
                    guard let q = pos[other] else { continue }
                    let d = p - q
                    let r = max(1e-3, simd_length(d))
                    let stiff = baseStiff / sqrt(Float(degs[n.id] ?? 1))
                    let mag = -stiff * (r - springLen) * weight
                    f += (d / r) * mag
                }
                // Centre pull.
                let pull = centerBase * sqrt(Float(degs[n.id] ?? 1))
                f += -p * pull
                forces[n.id] = f
            }
            for n in nodes {
                guard let p = pos[n.id], let v = vel[n.id], let f = forces[n.id] else { continue }
                let nv = (v + f) * damping
                vel[n.id] = nv
                pos[n.id] = p + nv
            }
        }
        // Convert to CGPoint.
        return Dictionary(uniqueKeysWithValues: pos.map { ($0, CGPoint(x: CGFloat($1.x), y: CGFloat($1.y))) })
    }

    // MARK: Tick

    private func tick() {
        guard !nodes.isEmpty else { return }
        alpha = max(0, alpha * alphaDecay)
        if alpha < 0.001 && activeDragId == nil { return }

        // Build SIMD position array in node order to match Barnes-Hut input.
        var posSIMD: [UUID: SIMD2<Float>] = [:]
        for (id, p) in positions {
            posSIMD[id] = SIMD2(Float(p.x), Float(p.y))
        }
        let positionsArray = nodes.compactMap { posSIMD[$0.id] }
        let bounds = Self.computeBounds(positionsArray)
        let tree = BarnesHutQuadtree(positions: positionsArray, bounds: bounds)

        var forces: [UUID: SIMD2<Float>] = [:]
        for n in nodes {
            guard let p = posSIMD[n.id] else { continue }
            var f = tree.repulsiveForce(at: p, theta: theta, k: repulsion)
            // Springs.
            for (other, weight) in adjacency[n.id] ?? [] {
                guard let q = posSIMD[other] else { continue }
                let d = p - q
                let r = max(1e-3, simd_length(d))
                let stiff = baseSpringStiffness / sqrt(Float(degrees[n.id] ?? 1))
                let mag = -stiff * (r - springLength) * Float(weight)
                f += (d / r) * mag
            }
            // Centre pull.
            let pull = centerPullBase * sqrt(Float(degrees[n.id] ?? 1))
            f += -p * pull
            forces[n.id] = f
        }

        // Integrate.
        var newPositions = positions
        for n in nodes {
            if pinnedByDrag.contains(n.id) || activeDragId == n.id { continue }
            let v = velocities[n.id] ?? .zero
            let f = forces[n.id] ?? .zero
            let nv = (v + f * alpha) * damping
            velocities[n.id] = sanitize(nv)
            if let p = posSIMD[n.id] {
                let np = sanitize(p + nv)
                newPositions[n.id] = CGPoint(x: CGFloat(np.x), y: CGFloat(np.y))
            }
        }
        positions = newPositions
    }

    /// Replace NaN/Inf components with zero — a single bad node poisons
    /// every subsequent quadtree build and the symptom is a frozen graph.
    private func sanitize(_ v: SIMD2<Float>) -> SIMD2<Float> {
        var out = v
        if !out.x.isFinite { out.x = 0 }
        if !out.y.isFinite { out.y = 0 }
        return out
    }

    // MARK: Helpers

    private static func buildAdjacency(edges: [MemoryEdge]) -> [UUID: [(UUID, Float)]] {
        var out: [UUID: [(UUID, Float)]] = [:]
        for e in edges {
            out[e.from, default: []].append((e.to, Float(e.weight)))
            out[e.to, default: []].append((e.from, Float(e.weight)))
        }
        return out
    }

    private static func computeBounds(_ ps: [SIMD2<Float>]) -> SIMD4<Float> {
        guard !ps.isEmpty else { return SIMD4(-100, -100, 100, 100) }
        var minX = ps[0].x, maxX = ps[0].x
        var minY = ps[0].y, maxY = ps[0].y
        for p in ps.dropFirst() {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        // Inflate by 5% so points on the boundary aren't right on the edge.
        let dx = (maxX - minX) * 0.05 + 1
        let dy = (maxY - minY) * 0.05 + 1
        return SIMD4(minX - dx, minY - dy, maxX + dx, maxY + dy)
    }

    private func seedPosition(for node: MemoryNode, in nodes: [MemoryNode]) -> CGPoint {
        // Prefer placing next to an already-positioned neighbour.
        if let neighbours = adjacency[node.id] {
            for (nid, _) in neighbours {
                if let p = positions[nid] {
                    return CGPoint(x: p.x + .random(in: -25...25),
                                   y: p.y + .random(in: -25...25))
                }
            }
        }
        // Else random near origin.
        return CGPoint(x: .random(in: -150...150), y: .random(in: -150...150))
    }
}
```

- [ ] **Step 4.4: Run all LiveLayoutEngine tests + Barnes-Hut tests, verify pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' \
  -only-testing:NustoTests/LiveLayoutEngineTests \
  -only-testing:NustoTests/BarnesHutQuadtreeTests test 2>&1 | tail -15
```

Expected: all pass. If any test from the OLD file (e.g. one that depended on `largeGraphThreshold` behaviour) breaks, delete it — that behaviour is no longer part of the contract.

- [ ] **Step 4.5: Commit**

```bash
git add Sources/Atlas/Graph/LiveLayoutEngine.swift Tests/AtlasTests/LiveLayoutEngineTests.swift
git commit -m "refactor(atlas-graph): LiveLayoutEngine on Barnes-Hut + retuned forces

O(N²) repulsion → O(N log N) via BarnesHutQuadtree. New parameters
(springLength 35, repulsion 1500, degree-weighted centre pull) produce
organic clusters; baselineAlpha removed (no idle breathing). NaN sweep
after each integration step. Public API and call sites unchanged.

New static warmup(nodes:edges:iterations:) replaces ForceDirectedLayout.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>"
```

---

## Task 5: Migrate `MemoryStore` + retire `ForceDirectedLayout`

**Files:**
- Modify: `Sources/Atlas/Memory/MemoryStore.swift` (two call sites)
- Delete: `Sources/Atlas/Graph/ForceDirectedLayout.swift`
- Delete: `Tests/AtlasTests/ForceDirectedLayoutTests.swift`

- [ ] **Step 5.1: Replace the two `ForceDirectedLayout.compute` call sites in `MemoryStore`**

In `Sources/Atlas/Memory/MemoryStore.swift`, find the block starting around line 113:

```swift
                let layoutBounds = isLarge
                    ? CGRect(x: 0, y: 0, width: 2400, height: 1600)
                    : CGRect(x: 0, y: 0, width: 1200, height: 800)
                let layoutIterations = isLarge ? 80 : 200
                let computedPositions = await Task.detached(priority: .userInitiated) {
                    ForceDirectedLayout.compute(
                        nodes: nodesCopy, edges: edgesCopy,
                        bounds: layoutBounds, iterations: layoutIterations
                    )
                }.value
```

Replace with:

```swift
                let layoutIterations = isLarge ? 120 : 200
                let computedPositions = await Task.detached(priority: .userInitiated) {
                    LiveLayoutEngine.warmup(
                        nodes: nodesCopy,
                        edges: edgesCopy,
                        iterations: layoutIterations
                    )
                }.value
```

The `layoutBounds` parameter goes away — Barnes-Hut has no bounds. Also delete the local `let layoutBounds = ...` line above and any orphaned comment referencing it.

Then find `seedFromDemo()` (around line 142):

```swift
        engine.seed(positions: ForceDirectedLayout.compute(nodes: demo, edges: demoEdges))
```

Replace with:

```swift
        engine.seed(positions: LiveLayoutEngine.warmup(nodes: demo, edges: demoEdges))
```

- [ ] **Step 5.2: Delete the old layout module and its tests**

```bash
git rm Sources/Atlas/Graph/ForceDirectedLayout.swift \
       Tests/AtlasTests/ForceDirectedLayoutTests.swift
```

- [ ] **Step 5.3: Build + run all atlas tests**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test 2>&1 | tail -25
```

Expected: full test suite passes; no leftover `ForceDirectedLayout` references.

- [ ] **Step 5.4: Commit**

```bash
git add Sources/Atlas/Memory/MemoryStore.swift
git commit -m "refactor(atlas-graph): MemoryStore uses LiveLayoutEngine.warmup

Both initial-scan and demo-seed paths now call the engine's static
warmup. ForceDirectedLayout.swift + its tests deleted.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>"
```

---

## Task 6: Metal types + shaders

**Files:**
- Create: `Sources/Atlas/Metal/MetalTypes.swift`
- Create: `Sources/Atlas/Metal/Shaders.metal`

This task adds compile artefacts that aren't used yet; the build must stay green. Xcode's SPM target should auto-pick up `.metal` and the `.swift` file under `Sources/`.

- [ ] **Step 6.1: Create `MetalTypes.swift`**

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import simd

/// Per-node instance attributes. Layout MUST match `NodeInstance` in
/// Shaders.metal (Swift uses default struct layout — keep field order
/// identical and use SIMD types so alignment matches Metal's `[[stage_in]]`).
struct NodeInstance {
    var position: SIMD2<Float>   // layout space
    var radius:   Float          // layout-space radius (sqrt-degree scaled)
    var alpha:    Float          // 0…1 — base alpha (focus dimming applied in fragment via uniforms)
    var colorTier: Float         // 0 = idle leaf, 1 = idle hub, 2 = focus, 3 = neighbour, 4 = dimmed
}

/// Per-edge instance. Endpoints are layout-space.
struct EdgeInstance {
    var from:  SIMD2<Float>
    var to:    SIMD2<Float>
    var alpha: Float
    var isFocusEdge: Float      // 0 or 1 — purple if 1
}

/// View → clip-space transform uniforms. `origin` is the layout-origin
/// expressed in screen pixels (= viewport-centre + offset); `scale` is
/// layout points → screen points.
struct ViewportUniforms {
    var origin:    SIMD2<Float>
    var scale:     Float
    /// Viewport size in points. Metal NDC is [-1, 1] regardless of the
    /// drawable's underlying pixel count, so points work end-to-end and
    /// the shader's radius clamp [1.2, 60] reads as points.
    var viewportSize: SIMD2<Float>
    /// 0…1 reveal interpolation between viewport centre and final position.
    var revealProgress: Float
    /// Global multiplier on edge alpha; ramps with reveal phase 3.
    var edgesOpacity:   Float
}
```

- [ ] **Step 6.2: Create `Shaders.metal`**

```metal
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

#include <metal_stdlib>
using namespace metal;

struct NodeInstance {
    float2 position;
    float  radius;
    float  alpha;
    float  colorTier;
};

struct EdgeInstance {
    float2 from;
    float2 to;
    float  alpha;
    float  isFocusEdge;
};

struct ViewportUniforms {
    float2 origin;
    float  scale;
    float2 viewportSize;
    float  revealProgress;
    float  edgesOpacity;
};

// Convert layout-space point → clip space [-1, 1].
inline float2 toClip(float2 layoutPos, constant ViewportUniforms& vp) {
    // Reveal: nodes fly out from viewport centre (origin point in screen
    // space) → final layout point. For edges we use the same vertex math
    // on each endpoint independently.
    // origin = viewport-centre-pixel + offset-pixel. Centre is origin
    // when offset is zero, which is what we want at reveal=0.
    float2 final = layoutPos * vp.scale + vp.origin;
    float2 centre = vp.origin;     // collapse to origin during reveal
    float2 screen = mix(centre, final, vp.revealProgress);
    // viewportSize is in points (= bounds.size). NDC origin is bottom-left,
    // screen origin is top-left → flip Y.
    float2 ndc = (screen / vp.viewportSize) * 2.0 - 1.0;
    ndc.y = -ndc.y;
    return ndc;
}

// ---------- EDGES (line list) ----------

struct EdgeVertexOut {
    float4 position [[position]];
    float  alpha;
    float  isFocusEdge;
};

vertex EdgeVertexOut vertex_edge(uint vid [[vertex_id]],
                                 uint iid [[instance_id]],
                                 constant EdgeInstance* edges [[buffer(0)]],
                                 constant ViewportUniforms& vp [[buffer(1)]]) {
    EdgeInstance e = edges[iid];
    float2 layoutPos = (vid == 0) ? e.from : e.to;
    EdgeVertexOut out;
    out.position = float4(toClip(layoutPos, vp), 0, 1);
    out.alpha = e.alpha * vp.edgesOpacity;
    out.isFocusEdge = e.isFocusEdge;
    return out;
}

fragment float4 fragment_edge(EdgeVertexOut in [[stage_in]]) {
    // Idle: foreground (#c0caf5) at low alpha. Focus: purpleClaude (#bb9af7).
    const float3 idle  = float3(0xc0/255.0, 0xca/255.0, 0xf5/255.0);
    const float3 focus = float3(0xbb/255.0, 0x9a/255.0, 0xf7/255.0);
    float3 rgb = mix(idle, focus, in.isFocusEdge);
    return float4(rgb, in.alpha);
}

// ---------- NODES (instanced quads with SDF) ----------

struct NodeVertexOut {
    float4 position [[position]];
    float2 uv;             // [-1, 1]² inside the quad
    float  radiusPx;       // screen-space radius in pixels (post-clamp)
    float  alpha;
    float  colorTier;
};

vertex NodeVertexOut vertex_node(uint vid [[vertex_id]],
                                 uint iid [[instance_id]],
                                 constant NodeInstance* nodes [[buffer(0)]],
                                 constant ViewportUniforms& vp [[buffer(1)]]) {
    // Quad corners in [-1, 1].
    const float2 corners[4] = {
        float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1)
    };
    float2 uv = corners[vid];
    NodeInstance n = nodes[iid];

    // Screen-space pixel radius, clamped to avoid sub-pixel aliasing
    // (< 1.2pt) and overrun (> 60pt).
    float pixelRadius = clamp(n.radius * vp.scale, 1.2, 60.0);

    // Centre in clip space.
    float2 centreClip = toClip(n.position, vp);
    // Convert pixel radius to clip-space delta on both axes.
    float2 clipRadius = (pixelRadius / vp.viewportSize) * 2.0;
    float2 clip = centreClip + uv * clipRadius * float2(1.0, -1.0);

    NodeVertexOut out;
    out.position = float4(clip, 0, 1);
    out.uv = uv;
    out.radiusPx = pixelRadius;
    out.alpha = n.alpha;
    out.colorTier = n.colorTier;
    return out;
}

fragment float4 fragment_node(NodeVertexOut in [[stage_in]]) {
    // SDF circle: signed distance to unit circle = length(uv) - 1.
    float d = length(in.uv) - 1.0;
    // 1-pixel-wide antialiased edge; thickness scaled by inverse pixel
    // radius so larger circles still antialias by ~1 px.
    float aa = max(1e-3, 1.0 / in.radiusPx);
    float coverage = smoothstep(0.0, -aa, d);
    if (coverage < 0.01) discard_fragment();

    // Tier colour table: matches AtlasPalette + spec.
    //   0 idle leaf      → foreground 70%
    //   1 idle hub       → foreground 90%
    //   2 focus          → purpleClaude 100%
    //   3 neighbour      → foreground 95%
    //   4 dimmed         → foreground 12%
    const float3 fg     = float3(0xc0/255.0, 0xca/255.0, 0xf5/255.0);
    const float3 purple = float3(0xbb/255.0, 0x9a/255.0, 0xf7/255.0);
    float3 rgb;
    float a = in.alpha;
    int tier = int(in.colorTier);
    switch (tier) {
        case 0: rgb = fg;     a *= 0.70; break;
        case 1: rgb = fg;     a *= 0.90; break;
        case 2: rgb = purple; a *= 1.00; break;
        case 3: rgb = fg;     a *= 0.95; break;
        default: rgb = fg;    a *= 0.12; break;
    }
    return float4(rgb, a * coverage);
}
```

- [ ] **Step 6.3: Build (no tests yet)**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' build 2>&1 | tail -10
```

Expected: `BUILD SUCCEEDED`. The .metal file should be picked up automatically. If not, run a manual project-file inclusion check — `MetalTypes.swift` should appear in the Nusto target by virtue of being under `Sources/`. Shaders.metal is compiled into the default metallib; verify with `xcrun metal-validate` only if build fails.

- [ ] **Step 6.4: Commit**

```bash
git add Sources/Atlas/Metal/MetalTypes.swift Sources/Atlas/Metal/Shaders.metal
git commit -m "feat(atlas-graph): Metal types + node/edge shaders

NodeInstance / EdgeInstance / ViewportUniforms matching the Metal
struct layout. Two pipelines: instanced SDF nodes + line-list edges.
Antialiased circle via length-uv SDF; tier-keyed colour table for
focus / neighbour / dim / idle. Reveal animation interpolates in the
vertex shader from viewport centre to final layout position.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>"
```

---

## Task 7: `GraphRenderer` — the MTKViewDelegate

**Files:**
- Create: `Sources/Atlas/Metal/GraphRenderer.swift`

No automated tests for the renderer itself (GPU-bound, hard to assert without a snapshot harness). The smoke verification is the next task — once `GraphMetalView` instantiates the renderer, the app must launch without crashing on init.

- [ ] **Step 7.1: Implement `GraphRenderer`**

`Sources/Atlas/Metal/GraphRenderer.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import Foundation
import Metal
import MetalKit
import simd

final class GraphRenderer: NSObject, MTKViewDelegate {

    // Input state — set from SwiftUI before each frame.
    var positions: [UUID: CGPoint] = [:]
    var nodes: [MemoryNode] = []
    var edges: [MemoryEdge] = []
    var degrees: [UUID: Int] = [:]
    var focusedId: UUID?
    var neighbours: Set<UUID> = []
    var dimmed: Set<UUID> = []
    var viewportUniforms: ViewportUniforms = ViewportUniforms(
        origin: .zero, scale: 1,
        viewportSize: SIMD2(1, 1),
        revealProgress: 1, edgesOpacity: 1)
    var showSimilarityEdges: Bool = true

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let nodePipeline: MTLRenderPipelineState
    private let edgePipeline: MTLRenderPipelineState
    private var nodeBuffer: MTLBuffer?
    private var edgeBuffer: MTLBuffer?
    private var uniformBuffer: MTLBuffer

    enum InitError: Error { case noLibrary, noFunction(String), pipelineFailed }

    init(device: MTLDevice) throws {
        self.device = device
        guard let q = device.makeCommandQueue() else { throw InitError.pipelineFailed }
        self.commandQueue = q

        guard let lib = device.makeDefaultLibrary() else { throw InitError.noLibrary }
        let vNode = try Self.requireFn(lib, "vertex_node")
        let fNode = try Self.requireFn(lib, "fragment_node")
        let vEdge = try Self.requireFn(lib, "vertex_edge")
        let fEdge = try Self.requireFn(lib, "fragment_edge")

        let nodeDesc = MTLRenderPipelineDescriptor()
        nodeDesc.vertexFunction = vNode
        nodeDesc.fragmentFunction = fNode
        nodeDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        nodeDesc.colorAttachments[0].isBlendingEnabled = true
        nodeDesc.colorAttachments[0].rgbBlendOperation = .add
        nodeDesc.colorAttachments[0].alphaBlendOperation = .add
        nodeDesc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        nodeDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
        nodeDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        nodeDesc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        self.nodePipeline = try device.makeRenderPipelineState(descriptor: nodeDesc)

        let edgeDesc = MTLRenderPipelineDescriptor()
        edgeDesc.vertexFunction = vEdge
        edgeDesc.fragmentFunction = fEdge
        edgeDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        edgeDesc.colorAttachments[0].isBlendingEnabled = true
        edgeDesc.colorAttachments[0].rgbBlendOperation = .add
        edgeDesc.colorAttachments[0].alphaBlendOperation = .add
        edgeDesc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        edgeDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
        edgeDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        edgeDesc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        self.edgePipeline = try device.makeRenderPipelineState(descriptor: edgeDesc)

        guard let ub = device.makeBuffer(length: MemoryLayout<ViewportUniforms>.stride,
                                         options: .storageModeShared) else {
            throw InitError.pipelineFailed
        }
        self.uniformBuffer = ub
        super.init()
    }

    private static func requireFn(_ lib: MTLLibrary, _ name: String) throws -> MTLFunction {
        guard let fn = lib.makeFunction(name: name) else { throw InitError.noFunction(name) }
        return fn
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // Renderer reads viewportSize off viewportUniforms set by SwiftUI;
        // nothing to do here.
    }

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let cmd = commandQueue.makeCommandBuffer() else { return }

        // Background = clear (Atlas backdrop shows through).
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        // Build per-frame buffers.
        rebuildEdgeBuffer()
        rebuildNodeBuffer()
        uniformBuffer.contents().copyMemory(from: withUnsafePointer(to: viewportUniforms) { $0 },
                                            byteCount: MemoryLayout<ViewportUniforms>.stride)

        guard let enc = cmd.makeRenderCommandEncoder(descriptor: descriptor) else { return }

        // Edges first (under nodes).
        if let eb = edgeBuffer, let count = edgeInstanceCount, count > 0 {
            enc.setRenderPipelineState(edgePipeline)
            enc.setVertexBuffer(eb, offset: 0, index: 0)
            enc.setVertexBuffer(uniformBuffer, offset: 0, index: 1)
            enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: 2, instanceCount: count)
        }
        // Nodes (instanced quad strip).
        if let nb = nodeBuffer, let count = nodeInstanceCount, count > 0 {
            enc.setRenderPipelineState(nodePipeline)
            enc.setVertexBuffer(nb, offset: 0, index: 0)
            enc.setVertexBuffer(uniformBuffer, offset: 0, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }

    // MARK: Instance buffer fills

    private var nodeInstanceCount: Int?
    private var edgeInstanceCount: Int?

    private func rebuildNodeBuffer() {
        var instances: [NodeInstance] = []
        instances.reserveCapacity(nodes.count)
        for n in nodes {
            guard let p = positions[n.id] else { continue }
            let degree = degrees[n.id] ?? 0
            let r = 2 + sqrt(Float(degree)) * 1.6
            let tier: Float
            if focusedId == n.id { tier = 2 }
            else if dimmed.contains(n.id) { tier = 4 }
            else if neighbours.contains(n.id) { tier = 3 }
            else if degree >= 5 { tier = 1 }
            else { tier = 0 }
            instances.append(NodeInstance(
                position: SIMD2(Float(p.x), Float(p.y)),
                radius: r, alpha: 1, colorTier: tier))
        }
        nodeInstanceCount = instances.count
        if instances.isEmpty { nodeBuffer = nil; return }
        let bytes = instances.count * MemoryLayout<NodeInstance>.stride
        if (nodeBuffer?.length ?? 0) < bytes {
            nodeBuffer = device.makeBuffer(length: bytes, options: .storageModeShared)
        }
        nodeBuffer?.contents().copyMemory(from: instances, byteCount: bytes)
    }

    private func rebuildEdgeBuffer() {
        var instances: [EdgeInstance] = []
        instances.reserveCapacity(edges.count)
        for e in edges {
            if e.kind == .similarity && !showSimilarityEdges { continue }
            guard let p1 = positions[e.from], let p2 = positions[e.to] else { continue }
            let endpointDimmed = dimmed.contains(e.from) || dimmed.contains(e.to)
            let focused = focusedId.map { e.from == $0 || e.to == $0 } ?? false
            let alpha: Float
            if endpointDimmed { alpha = 0.02 }
            else if focused { alpha = 0.75 }
            else { alpha = 0.08 }
            instances.append(EdgeInstance(
                from: SIMD2(Float(p1.x), Float(p1.y)),
                to:   SIMD2(Float(p2.x), Float(p2.y)),
                alpha: alpha,
                isFocusEdge: focused ? 1 : 0))
        }
        edgeInstanceCount = instances.count
        if instances.isEmpty { edgeBuffer = nil; return }
        let bytes = instances.count * MemoryLayout<EdgeInstance>.stride
        if (edgeBuffer?.length ?? 0) < bytes {
            edgeBuffer = device.makeBuffer(length: bytes, options: .storageModeShared)
        }
        edgeBuffer?.contents().copyMemory(from: instances, byteCount: bytes)
    }
}
```

- [ ] **Step 7.2: Build, verify**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' build 2>&1 | tail -10
```

Expected: `BUILD SUCCEEDED`.

- [ ] **Step 7.3: Commit**

```bash
git add Sources/Atlas/Metal/GraphRenderer.swift
git commit -m "feat(atlas-graph): GraphRenderer — MTKViewDelegate with two pipelines

Instanced node quads (4 verts × N instances) + edge line list (2 verts ×
M instances). Per-frame instance buffer fill computes radius (sqrt deg)
and colour tier; uniform buffer carries viewport transform + reveal +
edgesOpacity. Blend mode: standard premultiplied alpha over.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>"
```

---

## Task 8: `GraphMetalView` — NSViewRepresentable shell with event forwarding

**Files:**
- Create: `Sources/Atlas/Metal/GraphMetalView.swift`

- [ ] **Step 8.1: Implement**

`Sources/Atlas/Metal/GraphMetalView.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI
import MetalKit

/// Phase of a mouse drag — caller distinguishes start / continue / end.
enum GraphDragPhase { case began, changed, ended }

/// NSViewRepresentable wrapping an MTKView + GraphRenderer. The host
/// NSView overrides mouse / scroll / magnify and forwards via closures.
struct GraphMetalView: NSViewRepresentable {

    @ObservedObject var store: MemoryStore
    @ObservedObject var viewport: Viewport
    let focusedId: UUID?
    let neighbours: Set<UUID>
    let dimmed: Set<UUID>
    let degrees: [UUID: Int]
    let revealProgress: Double
    let edgesOpacity: Double

    let onMouseDown:  (CGPoint) -> Void
    let onMouseUp:    (CGPoint) -> Void
    let onMouseMoved: (CGPoint) -> Void
    let onDrag:       (CGPoint, GraphDragPhase) -> Void
    let onScroll:     (CGFloat, CGPoint) -> Void   // deltaY, screenPoint
    let onMagnify:    (CGFloat, CGPoint) -> Void   // magnification, screenPoint

    // MARK: NSViewRepresentable

    func makeNSView(context: Context) -> NSView {
        guard let device = MTLCreateSystemDefaultDevice(),
              let renderer = try? GraphRenderer(device: device) else {
            return Self.fallbackView()
        }
        let host = GraphMTKHost(frame: .zero)
        host.callbacks = self
        let mtk = MTKView(frame: .zero, device: device)
        mtk.framebufferOnly = false
        mtk.colorPixelFormat = .bgra8Unorm
        mtk.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        mtk.layer?.isOpaque = false
        mtk.delegate = renderer
        mtk.preferredFramesPerSecond = 60
        mtk.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(mtk)
        NSLayoutConstraint.activate([
            mtk.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            mtk.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            mtk.topAnchor.constraint(equalTo: host.topAnchor),
            mtk.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        host.mtkView = mtk
        host.renderer = renderer
        host.installTrackingArea()
        return host
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let host = nsView as? GraphMTKHost,
              let renderer = host.renderer,
              let mtk = host.mtkView else { return }
        host.callbacks = self
        // Push state into renderer.
        renderer.positions = store.engine.positions
        renderer.nodes = store.nodes
        renderer.edges = store.edges
        renderer.showSimilarityEdges = store.showSimilarityEdges
        renderer.degrees = degrees
        renderer.focusedId = focusedId
        renderer.neighbours = neighbours
        renderer.dimmed = dimmed
        let viewSize = mtk.bounds.size
        // Everything in `ViewportUniforms` is in points (not pixels). Metal
        // NDC is [-1, 1] regardless of the drawable's pixel count, so the
        // shader's `screen / viewportSize` produces correct [0, 1] just
        // from points. Keeping points end-to-end means the `radius clamp
        // [1.2, 60]` in the shader is in points too — what the design spec
        // assumes.
        let uni = viewport.uniforms(viewport: viewSize)
        renderer.viewportUniforms = ViewportUniforms(
            origin: uni.origin,
            scale:  uni.scale,
            viewportSize: SIMD2(Float(viewSize.width), Float(viewSize.height)),
            revealProgress: Float(revealProgress),
            edgesOpacity:   Float(edgesOpacity))
        mtk.setNeedsDisplay(mtk.bounds)
    }

    // MARK: Fallback

    private static func fallbackView() -> NSView {
        let host = NSView()
        let label = NSTextField(labelWithString: "Graph rendering unavailable")
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: host.centerYAnchor),
        ])
        return host
    }
}

/// The actual `NSView` that owns the MTKView and routes events.
final class GraphMTKHost: NSView {
    var mtkView: MTKView?
    var renderer: GraphRenderer?
    var callbacks: GraphMetalView?

    private var trackingArea: NSTrackingArea?
    private var dragInFlight = false

    override var isFlipped: Bool { true }   // align with screen coords used by SwiftUI

    func installTrackingArea() {
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingArea = t
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        installTrackingArea()
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        callbacks?.onMouseMoved(p)
    }

    override func mouseExited(with event: NSEvent) {
        callbacks?.onMouseMoved(CGPoint(x: -1, y: -1))
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        callbacks?.onMouseDown(p)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let phase: GraphDragPhase = dragInFlight ? .changed : .began
        dragInFlight = true
        callbacks?.onDrag(p, phase)
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if dragInFlight {
            dragInFlight = false
            callbacks?.onDrag(p, .ended)
        }
        callbacks?.onMouseUp(p)
    }

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let dy = event.scrollingDeltaY
        // Precise (trackpad) vs imprecise (Magic Mouse) — different multipliers.
        let k: CGFloat = event.hasPreciseScrollingDeltas ? 0.01 : 0.05
        callbacks?.onScroll(dy * k, p)
    }

    override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        callbacks?.onMagnify(event.magnification, p)
    }

    override var acceptsFirstResponder: Bool { true }
}
```

- [ ] **Step 8.2: Build**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' build 2>&1 | tail -10
```

Expected: `BUILD SUCCEEDED`.

- [ ] **Step 8.3: Commit**

```bash
git add Sources/Atlas/Metal/GraphMetalView.swift
git commit -m "feat(atlas-graph): GraphMetalView — NSViewRepresentable with event routing

Wraps MTKView + GraphRenderer in an NSView host that overrides mouse,
scroll, and magnify events and forwards via closures. Trackpad vs
Magic Mouse scroll deltas use different multipliers. Falls back to
'Graph rendering unavailable' label when Metal device init fails.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>"
```

---

## Task 9: `GraphLabelOverlay` + visibility tests

**Files:**
- Create: `Sources/Atlas/UI/GraphLabelOverlay.swift`
- Create: `Tests/AtlasTests/GraphLabelVisibilityTests.swift`

- [ ] **Step 9.1: Write the failing test for the visibility decision (pure function)**

`Tests/AtlasTests/GraphLabelVisibilityTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

final class GraphLabelVisibilityTests: XCTestCase {

    private let focused = UUID(), neighbour = UUID(), hub = UUID(), leaf = UUID()

    private func visible(at zoom: CGFloat,
                         id: UUID,
                         degree: Int) -> Bool {
        GraphLabelOverlay.isVisible(
            id: id,
            degree: degree,
            scale: zoom,
            focusedId: focused,
            neighbours: [neighbour])
    }

    func test_below06_noLabels() {
        XCTAssertFalse(visible(at: 0.5, id: focused, degree: 50))
        XCTAssertFalse(visible(at: 0.5, id: hub,     degree: 20))
        XCTAssertFalse(visible(at: 0.5, id: leaf,    degree: 1))
    }

    func test_06to10_focusedOnly() {
        XCTAssertTrue (visible(at: 0.8, id: focused,   degree: 1))
        XCTAssertFalse(visible(at: 0.8, id: neighbour, degree: 1))
        XCTAssertFalse(visible(at: 0.8, id: hub,       degree: 20))
        XCTAssertFalse(visible(at: 0.8, id: leaf,      degree: 1))
    }

    func test_10to18_hubsPlusFocusedAndNeighbours() {
        XCTAssertTrue (visible(at: 1.4, id: focused,   degree: 1))
        XCTAssertTrue (visible(at: 1.4, id: neighbour, degree: 1))
        XCTAssertTrue (visible(at: 1.4, id: hub,       degree: 5))
        XCTAssertFalse(visible(at: 1.4, id: leaf,      degree: 4))
    }

    func test_18plus_all() {
        XCTAssertTrue(visible(at: 1.9, id: focused,   degree: 0))
        XCTAssertTrue(visible(at: 1.9, id: neighbour, degree: 0))
        XCTAssertTrue(visible(at: 1.9, id: hub,       degree: 12))
        XCTAssertTrue(visible(at: 1.9, id: leaf,      degree: 1))
    }
}
```

- [ ] **Step 9.2: Verify fails**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' \
  -only-testing:NustoTests/GraphLabelVisibilityTests test 2>&1 | tail -10
```

Expected: build fails on `GraphLabelOverlay`.

- [ ] **Step 9.3: Implement**

`Sources/Atlas/UI/GraphLabelOverlay.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI
import simd

struct GraphLabelOverlay: View {
    let positions: [UUID: CGPoint]
    let nodes: [MemoryNode]
    let degrees: [UUID: Int]
    let focusedId: UUID?
    let neighbours: Set<UUID>
    @ObservedObject var viewport: Viewport
    let viewportSize: CGSize

    var body: some View {
        ZStack {
            ForEach(nodes) { node in
                if let p = positions[node.id],
                   Self.isVisible(id: node.id,
                                  degree: degrees[node.id] ?? 0,
                                  scale: viewport.scale,
                                  focusedId: focusedId,
                                  neighbours: neighbours) {
                    let layoutPoint = SIMD2<Float>(Float(p.x), Float(p.y))
                    let screen = viewport.screenFromLayout(layoutPoint, viewport: viewportSize)
                    Text(node.displayName)
                        .font(.system(size: 9 + log2(CGFloat((degrees[node.id] ?? 0) + 1))))
                        .foregroundColor(Color(red: 218/255, green: 220/255, blue: 223/255))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 200)
                        .fixedSize()
                        .position(x: screen.x, y: screen.y + Self.labelYOffset(degree: degrees[node.id] ?? 0))
                        .opacity(Self.opacity(scale: viewport.scale,
                                              isFocused: node.id == focusedId,
                                              isNeighbour: neighbours.contains(node.id),
                                              degree: degrees[node.id] ?? 0))
                        .allowsHitTesting(false)
                }
            }
        }
    }

    /// Per-spec Q5 thresholds.
    static func isVisible(id: UUID,
                          degree: Int,
                          scale: CGFloat,
                          focusedId: UUID?,
                          neighbours: Set<UUID>) -> Bool {
        if scale < 0.6 { return false }
        if scale < 1.0 { return id == focusedId }
        if scale < 1.8 { return id == focusedId || neighbours.contains(id) || degree >= 5 }
        return true
    }

    /// 0.2-zoom fade window across each threshold to avoid pop-in.
    private static func opacity(scale: CGFloat,
                                isFocused: Bool,
                                isNeighbour: Bool,
                                degree: Int) -> Double {
        let threshold: CGFloat
        if isFocused {
            threshold = 0.6
        } else if isNeighbour {
            threshold = 1.0
        } else if degree >= 5 {
            threshold = 1.0
        } else {
            threshold = 1.8
        }
        let progress = (scale - threshold) / 0.2
        return Double(min(max(progress, 0), 1))
    }

    /// Place label below the dot, gap scales gently with radius.
    private static func labelYOffset(degree: Int) -> CGFloat {
        let r = 2 + sqrt(CGFloat(degree)) * 1.6
        return r + 12
    }
}
```

- [ ] **Step 9.4: Verify tests pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' \
  -only-testing:NustoTests/GraphLabelVisibilityTests test 2>&1 | tail -10
```

Expected: all 4 tests pass.

- [ ] **Step 9.5: Commit**

```bash
git add Sources/Atlas/UI/GraphLabelOverlay.swift Tests/AtlasTests/GraphLabelVisibilityTests.swift
git commit -m "feat(atlas-graph): GraphLabelOverlay — zoom-aware SwiftUI text layer

Per spec Q5: <0.6 none, 0.6-1 focused, 1-1.8 hubs+focus+neighbours,
≥1.8 all. Font size = 9 + log2(degree+1); 0.2-zoom opacity fade across
each threshold. Pure isVisible() is unit-tested.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>"
```

---

## Task 10: Rewrite `AtlasGraphView` — wire everything together

**Files:**
- Modify: `Sources/Atlas/UI/AtlasGraphView.swift` (replace the whole file)
- Delete: `Sources/Atlas/UI/NodeView.swift`
- Delete: `Sources/Atlas/UI/EdgeRenderer.swift`
- Modify: `Sources/Atlas/UI/AtlasFullMode.swift` (two stale comments)

This task replaces the ForEach + NodeView + EdgeRenderer rendering subtree with `GraphMetalView` + `GraphLabelOverlay`, owned `Viewport`, and a `HitTester` rebuilt on node changes. The `AtlasLoadingOrbit` keeps working — it's a SwiftUI sibling of the Metal view.

- [ ] **Step 10.1: Replace `AtlasGraphView.swift`**

Overwrite the entire file with:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI
import simd

struct AtlasGraphView: View {
    @ObservedObject var store: MemoryStore
    @ObservedObject var engine: LiveLayoutEngine
    @Binding var selectedNodeId: UUID?
    let visibleNodeIds: Set<UUID>
    let reduceMotion: Bool
    let revealProgress: Double
    let edgesOpacity: Double
    let showLoadingIndicator: Bool

    @StateObject private var viewport = Viewport()
    @State private var hoveredNodeId: UUID?
    @State private var hitTester: HitTester = HitTester(positions: [:], radii: [:])
    @State private var cachedNodeDegrees: [UUID: Int] = [:]
    @State private var dragAnchor: (id: UUID, origin: CGPoint)?
    @State private var hasFitted = false

    init(
        store: MemoryStore,
        selectedNodeId: Binding<UUID?>,
        visibleNodeIds: Set<UUID> = [],
        reduceMotion: Bool = false,
        revealProgress: Double = 1,
        edgesOpacity: Double = 1,
        showLoadingIndicator: Bool = false
    ) {
        self.store = store
        self.engine = store.engine
        self._selectedNodeId = selectedNodeId
        self.visibleNodeIds = visibleNodeIds
        self.reduceMotion = reduceMotion
        self.revealProgress = revealProgress
        self.edgesOpacity = edgesOpacity
        self.showLoadingIndicator = showLoadingIndicator
    }

    var body: some View {
        GeometryReader { geo in
            let focusId = hoveredNodeId ?? selectedNodeId
            let neighbourSet = neighbours(of: focusId)
            let dimmedSet = computeDimmed()
            ZStack {
                if showLoadingIndicator {
                    AtlasLoadingOrbit(reduceMotion: reduceMotion)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                        .transition(.opacity)
                } else {
                    GraphMetalView(
                        store: store,
                        viewport: viewport,
                        focusedId: focusId,
                        neighbours: neighbourSet,
                        dimmed: dimmedSet,
                        degrees: cachedNodeDegrees,
                        revealProgress: revealProgress,
                        edgesOpacity: edgesOpacity,
                        onMouseDown:  { p in handleMouseDown(at: p, viewport: geo.size) },
                        onMouseUp:    { p in handleMouseUp(at: p, viewport: geo.size) },
                        onMouseMoved: { p in handleMouseMoved(at: p, viewport: geo.size) },
                        onDrag:       { p, phase in handleDrag(at: p, phase: phase, viewport: geo.size) },
                        onScroll:     { dy, p in handleScroll(dy: dy, anchor: p, viewport: geo.size) },
                        onMagnify:    { m, p in handleMagnify(by: m, anchor: p, viewport: geo.size) })
                    GraphLabelOverlay(
                        positions: engine.positions,
                        nodes: store.nodes,
                        degrees: cachedNodeDegrees,
                        focusedId: focusId,
                        neighbours: neighbourSet,
                        viewport: viewport,
                        viewportSize: geo.size)
                }
            }
            .background(Color.clear)
            .onAppear { refreshCaches(geo: geo.size) }
            .onChange(of: store.nodes) { _ in refreshCaches(geo: geo.size) }
            .onChange(of: store.edges) { _ in refreshCaches(geo: geo.size) }
        }
    }

    // MARK: - Cache rebuild

    private func refreshCaches(geo: CGSize) {
        var degrees: [UUID: Int] = [:]
        for e in store.edges {
            degrees[e.from, default: 0] += 1
            degrees[e.to,   default: 0] += 1
        }
        cachedNodeDegrees = degrees
        var positions: [UUID: SIMD2<Float>] = [:]
        var radii: [UUID: Float] = [:]
        for (id, p) in engine.positions {
            positions[id] = SIMD2(Float(p.x), Float(p.y))
            let d = degrees[id] ?? 0
            radii[id] = 2 + sqrt(Float(d)) * 1.6
        }
        hitTester = HitTester(positions: positions, radii: radii)

        if !hasFitted && !engine.positions.isEmpty {
            viewport.fit(
                positions: Array(positions.values),
                viewport: geo, padding: 60)
            hasFitted = true
        }
    }

    private func neighbours(of focus: UUID?) -> Set<UUID> {
        guard let focus else { return [] }
        var out: Set<UUID> = []
        for e in store.edges {
            if e.from == focus { out.insert(e.to) }
            if e.to == focus { out.insert(e.from) }
        }
        return out
    }

    private func computeDimmed() -> Set<UUID> {
        guard !visibleNodeIds.isEmpty else { return [] }
        let all = Set(store.nodes.map { $0.id })
        return all.subtracting(visibleNodeIds)
    }

    // MARK: - Event handlers (screen coords → engine/viewport)

    private func handleMouseDown(at screen: CGPoint, viewport size: CGSize) {
        // No-op; click vs drag resolved on up/dragged.
    }

    private func handleMouseUp(at screen: CGPoint, viewport size: CGSize) {
        let layout = viewport.layoutFromScreen(screen, viewport: size)
        if let id = hitTester.node(at: layout) {
            selectedNodeId = id
        }
    }

    private func handleMouseMoved(at screen: CGPoint, viewport size: CGSize) {
        if screen.x < 0 { hoveredNodeId = nil; return }
        let layout = viewport.layoutFromScreen(screen, viewport: size)
        hoveredNodeId = hitTester.node(at: layout)
    }

    private func handleDrag(at screen: CGPoint,
                            phase: GraphDragPhase,
                            viewport size: CGSize) {
        let layout = viewport.layoutFromScreen(screen, viewport: size)
        switch phase {
        case .began:
            if let id = hitTester.node(at: layout) {
                if let origin = engine.positions[id] {
                    dragAnchor = (id: id, origin: origin)
                    engine.beginDrag(id)
                }
            } else {
                dragAnchor = nil
            }
        case .changed:
            if let anchor = dragAnchor {
                let target = CGPoint(x: CGFloat(layout.x), y: CGFloat(layout.y))
                engine.updateDragPosition(anchor.id, to: target)
            } else {
                // Empty-space drag: pan. Approximate by delta from previous screen.
                // Simpler path: rebase using ScrollEvent? Here, just translate
                // a single delta — onDrag fires frequently so we can't get a
                // delta cleanly; fall back to scroll-wheel for pan. (Q1
                // covered both; pan-by-drag empty space is a nice-to-have
                // and is implemented in Task 13 via a small accumulator.)
                _ = layout
            }
        case .ended:
            if let anchor = dragAnchor {
                engine.endDrag()
                if let p = engine.positions[anchor.id] {
                    engine.pin(anchor.id, at: p)
                }
                dragAnchor = nil
            }
        }
    }

    private func handleScroll(dy: CGFloat, anchor: CGPoint, viewport size: CGSize) {
        // dy is already mult'd by the platform-specific factor inside GraphMTKHost.
        let factor = exp(-dy)   // negative dy (scroll up) → factor > 1 → zoom in
        viewport.zoom(by: factor, around: anchor, in: size)
    }

    private func handleMagnify(by magnification: CGFloat, anchor: CGPoint, viewport size: CGSize) {
        viewport.zoom(by: 1 + magnification, around: anchor, in: size)
    }
}

// MARK: - Loading orbit (unchanged from previous implementation)

struct AtlasLoadingOrbit: View {
    let reduceMotion: Bool
    private static let orbitRadius: CGFloat = 24
    private static let dotSize: CGFloat = 5
    private static let centerSize: CGFloat = 7

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { ctx in
            let angle = reduceMotion ? 0 : rotationAngle(at: ctx.date)
            ZStack {
                Circle()
                    .fill(Palette.purpleClaude)
                    .frame(width: Self.centerSize, height: Self.centerSize)
                    .shadow(color: Palette.purpleClaude.opacity(0.7), radius: 4, x: 0, y: 0)
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .fill(Palette.purpleClaude.opacity(0.85))
                        .frame(width: Self.dotSize, height: Self.dotSize)
                        .offset(x: Self.orbitRadius)
                        .rotationEffect(.degrees(angle + Double(i) * 120))
                }
            }
            .frame(width: Self.orbitRadius * 2 + Self.dotSize,
                   height: Self.orbitRadius * 2 + Self.dotSize)
        }
    }

    private func rotationAngle(at date: Date) -> Double {
        let elapsed = date.timeIntervalSinceReferenceDate
        return (elapsed * 540).truncatingRemainder(dividingBy: 360)
    }
}
```

- [ ] **Step 10.2: Delete the old NodeView and EdgeRenderer**

```bash
git rm Sources/Atlas/UI/NodeView.swift Sources/Atlas/UI/EdgeRenderer.swift
```

- [ ] **Step 10.3: Update the two stale comments in `AtlasFullMode.swift`**

In `Sources/Atlas/UI/AtlasFullMode.swift`, replace:

```swift
        // Sync the legacy store-level edge toggle so EdgeRenderer sees
        // both filter knobs through one channel.
```

with:

```swift
        // Sync the store-level edge toggle so GraphRenderer's per-frame
        // edge-instance fill respects both filter knobs through one channel.
```

And replace:

```swift
            // Phase 3: edges trace in (EdgeRenderer fades; the cluster
            // glows ride along with `edgesOpacity` so the whole "wiring"
            // layer arrives together)
```

with:

```swift
            // Phase 3: edges trace in (GraphRenderer applies edgesOpacity
            // as a global multiplier on the edge fragment shader so the
            // "wiring" layer arrives together)
```

- [ ] **Step 10.4: Build + run all tests**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test 2>&1 | tail -30
```

Expected: full suite passes. If any test imports `NodeView` or `EdgeRenderer`, delete those tests — those types are gone.

- [ ] **Step 10.5: Manual smoke — launch the app**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' build && \
  open -a $(find ~/Library/Developer/Xcode/DerivedData -name 'Nusto.app' -print -quit)
```

Expected: app launches; open the atlas (whatever shortcut your build uses — typically a sidebar entry or ⌘-key combo from the toolbar). The graph should render via Metal. Visual checks:

- Faint gray edge web is always visible (not just on hover).
- Hub nodes are clearly larger than leaves (sqrt scaling).
- Hover or selection turns the focused node purple; incident edges turn purple.
- Pinch / scroll zooms around the cursor (anchor stays put).
- Labels appear only at zoom ≥ 0.6 per the spec rules.

If anything is visually wrong, **do not adjust parameters** in this step — note it and address in Task 11 or later (each fix is its own commit).

- [ ] **Step 10.6: Commit**

```bash
git add Sources/Atlas/UI/AtlasGraphView.swift Sources/Atlas/UI/AtlasFullMode.swift
git commit -m "feat(atlas-graph): wire Metal renderer + Viewport + HitTester

AtlasGraphView is now a shell that owns Viewport state and rebuilds a
HitTester on data changes. Renders via GraphMetalView (nodes/edges) +
GraphLabelOverlay (zoom-aware text); AtlasLoadingOrbit unchanged.
Deletes NodeView.swift and EdgeRenderer.swift. Updates two stale
comments in AtlasFullMode referencing the old EdgeRenderer.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>"
```

---

## Task 11: Pan-by-empty-space-drag

The Task 10 `handleDrag` left empty-space drag as a stub. Implement it.

**Files:**
- Modify: `Sources/Atlas/UI/AtlasGraphView.swift` (add `lastDragScreen` accumulator)

- [ ] **Step 11.1: Implement empty-space drag → pan**

In `AtlasGraphView`, add a state var:

```swift
    @State private var lastDragScreen: CGPoint?
```

Replace `handleDrag`:

```swift
    private func handleDrag(at screen: CGPoint,
                            phase: GraphDragPhase,
                            viewport size: CGSize) {
        let layout = viewport.layoutFromScreen(screen, viewport: size)
        switch phase {
        case .began:
            if let id = hitTester.node(at: layout) {
                if let origin = engine.positions[id] {
                    dragAnchor = (id: id, origin: origin)
                    engine.beginDrag(id)
                }
                lastDragScreen = nil
            } else {
                dragAnchor = nil
                lastDragScreen = screen
            }
        case .changed:
            if let anchor = dragAnchor {
                let target = CGPoint(x: CGFloat(layout.x), y: CGFloat(layout.y))
                engine.updateDragPosition(anchor.id, to: target)
            } else if let last = lastDragScreen {
                viewport.pan(by: CGSize(width: screen.x - last.x,
                                        height: screen.y - last.y))
                lastDragScreen = screen
            }
        case .ended:
            if let anchor = dragAnchor {
                engine.endDrag()
                if let p = engine.positions[anchor.id] {
                    engine.pin(anchor.id, at: p)
                }
                dragAnchor = nil
            }
            lastDragScreen = nil
        }
    }
```

- [ ] **Step 11.2: Build + manual smoke**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' build 2>&1 | tail -10
```

Drag in empty space → graph pans; drag on a node → that node moves and the rest reflows.

- [ ] **Step 11.3: Commit**

```bash
git add Sources/Atlas/UI/AtlasGraphView.swift
git commit -m "feat(atlas-graph): pan by dragging empty space

Drag started on empty space accumulates a screen-delta and feeds it to
Viewport.pan(by:). Drag on a node still routes to engine drag.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>"
```

---

## Task 12: Fit-to-view button in the toolbar + ⌘0 shortcut

**Files:**
- Modify: `Sources/Atlas/UI/AtlasToolbar.swift` (add a "Fit" button next to RefreshButton; add a `onFit` closure to the toolbar's init)
- Modify: `Sources/Atlas/UI/AtlasFullMode.swift` (add `@State fitPulse: Bool = false`; pass `onFit: { fitPulse.toggle() }` to the toolbar; pass `fitPulse` into `AtlasGraphView`; also bind ⌘0)
- Modify: `Sources/Atlas/UI/AtlasGraphView.swift` (accept `fitPulse: Bool`; track viewport size in `@State`; `.onChange(of: fitPulse)` calls `viewport.fit(...)`)

Wiring rationale: `Viewport` lives inside `AtlasGraphView`'s `@StateObject`, so we can't reach it from the toolbar. Instead the toolbar emits a "fit pulse" — a bool that toggles on each tap — and `AtlasGraphView` listens for the change via `.onChange`.

- [ ] **Step 12.1: Add a `FitButton` to `AtlasToolbar`**

Open `Sources/Atlas/UI/AtlasToolbar.swift`. Add a closure parameter to the `AtlasToolbar` init:

```swift
struct AtlasToolbar: View {
    @ObservedObject var store: MemoryStore
    @ObservedObject var filters: AtlasFilterState
    let onClose: () -> Void
    let onFit: () -> Void           // NEW
    @FocusState private var searchFocused: Bool
    // ... rest unchanged
```

In `body`, just before `RefreshButton`, add:

```swift
            FitButton(onTap: onFit)
            RefreshButton(isScanning: store.isScanning) {
                Task { await store.refresh() }
            }
```

Then append, below the `private struct CloseButton` definition:

```swift
/// "Fit to view" — recentres and re-scales the graph to the current
/// node bbox. Same visual idiom as RefreshButton / CloseButton.
private struct FitButton: View {
    let onTap: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            Image(systemName: "viewfinder")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(isHovered ? Palette.cyan : Palette.cyan.opacity(0.7))
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered
                            ? Palette.cyan.opacity(0.12)
                            : Palette.cyan.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Palette.cyan.opacity(isHovered ? 0.4 : 0.2),
                                      lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(String(localized: "atlas.toolbar.fit.tooltip"))
        .keyboardShortcut("0", modifiers: .command)
    }
}
```

Add the localised string `"atlas.toolbar.fit.tooltip" = "Fit to view"` to `Localizable.strings` (or your equivalent). If the project doesn't yet split strings out per-key, use the literal `"Fit to view"` in `.help(...)` instead.

- [ ] **Step 12.2: Wire the toolbar in `AtlasFullMode`**

In `Sources/Atlas/UI/AtlasFullMode.swift`, add to the existing `@State` block:

```swift
    @State private var fitPulse: Bool = false
```

Find the call site that instantiates `AtlasToolbar(...)` and add the new closure:

```swift
            AtlasToolbar(
                store: store,
                filters: filters,
                onClose: { ... existing ... },
                onFit: { fitPulse.toggle() })
```

Find the call site that instantiates `AtlasGraphView(...)` and add the new parameter (placement: after `showLoadingIndicator`):

```swift
            AtlasGraphView(
                store: store,
                selectedNodeId: $selectedNodeId,
                visibleNodeIds: visibleNodeIds,
                reduceMotion: reduceMotion,
                revealProgress: revealProgress,
                edgesOpacity: edgesOpacity,
                showLoadingIndicator: loadPhase == .loading,
                fitPulse: fitPulse)
```

- [ ] **Step 12.3: Listen for `fitPulse` in `AtlasGraphView`**

In `Sources/Atlas/UI/AtlasGraphView.swift`, add a stored property:

```swift
    let fitPulse: Bool
```

Add to the `init` parameter list (with default `false` so existing callers compile):

```swift
        fitPulse: Bool = false
```

Inside `init`, store it: `self.fitPulse = fitPulse`.

Track viewport size in `@State` so the `.onChange` handler can use it outside of the `GeometryReader` closure. Add:

```swift
    @State private var viewportSize: CGSize = .zero
```

Inside the `GeometryReader { geo in ... }` body, immediately set:

```swift
            Color.clear
                .onAppear { viewportSize = geo.size }
                .onChange(of: geo.size) { viewportSize = $0 }
```

(Place this as the first item in the `ZStack`.)

Then attach the fit handler at the outer level, after the `.onChange(of: store.edges)`:

```swift
            .onChange(of: fitPulse) { _ in
                let pts = engine.positions.values.map {
                    SIMD2<Float>(Float($0.x), Float($0.y))
                }
                viewport.fit(positions: pts, viewport: viewportSize, padding: 60)
            }
```

- [ ] **Step 12.4: Build + manual smoke**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' build 2>&1 | tail -10
```

Pan/zoom the graph, then press ⌘0 or click the new viewfinder button — the graph re-centres and fits.

- [ ] **Step 12.5: Commit**

```bash
git add Sources/Atlas/UI/AtlasToolbar.swift \
        Sources/Atlas/UI/AtlasFullMode.swift \
        Sources/Atlas/UI/AtlasGraphView.swift
git commit -m "feat(atlas-graph): Fit-to-view button + ⌘0 shortcut

Toolbar gains a viewfinder FitButton that toggles a fitPulse Bool;
AtlasGraphView listens via .onChange and calls viewport.fit() with the
current node bbox. ⌘0 is bound on the button via .keyboardShortcut.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>"
```

---

## Task 13: Accessibility overlay (button group above MTKView)

**Files:**
- Modify: `Sources/Atlas/UI/AtlasGraphView.swift`

`MTKView` is opaque to VoiceOver. We overlay invisible `Button(action:)` views per visible node so VoiceOver can read names and trigger selection.

- [ ] **Step 13.1: Add the overlay layer**

Inside `AtlasGraphView.body`, beneath the `GraphLabelOverlay`, add:

```swift
                    // Accessibility: a transparent button per node so
                    // VoiceOver can read names and trigger select. We
                    // limit to ≤ 200 nodes to keep VoiceOver responsive
                    // — at higher counts a11y degrades to "graph area".
                    if store.nodes.count <= 200 {
                        ZStack {
                            ForEach(store.nodes) { node in
                                if let p = engine.positions[node.id] {
                                    let layoutPoint = SIMD2<Float>(Float(p.x), Float(p.y))
                                    let screen = viewport.screenFromLayout(layoutPoint, viewport: geo.size)
                                    Button(action: { selectedNodeId = node.id }) {
                                        Color.clear.frame(width: 22, height: 22)
                                    }
                                    .buttonStyle(.plain)
                                    .position(x: screen.x, y: screen.y)
                                    .accessibilityLabel(node.displayName)
                                    .accessibilityHint("Memory node, degree \(cachedNodeDegrees[node.id] ?? 0)")
                                    .opacity(0.001) // not zero (which disables tap)
                                }
                            }
                        }
                        .allowsHitTesting(false) // Metal owns hit-testing; this layer is a11y-only
                    }
```

The `allowsHitTesting(false)` is intentional — without it, the buttons would intercept mouse events meant for the Metal layer. VoiceOver still sees them via accessibility traversal.

- [ ] **Step 13.2: Build + manual VoiceOver smoke**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' build 2>&1 | tail -10
```

Turn on VoiceOver (⌘F5), tab into the graph — names should be readable. Mouse interaction should still hit Metal-layer nodes (not the invisible buttons).

- [ ] **Step 13.3: Commit**

```bash
git add Sources/Atlas/UI/AtlasGraphView.swift
git commit -m "feat(atlas-graph): a11y overlay — invisible buttons per visible node

Transparent button group above the Metal view exposes node names and
degrees to VoiceOver. Caps at 200 nodes to keep VO traversal snappy.
allowsHitTesting(false) preserves mouse routing to the Metal layer.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>"
```

---

## Task 14: Final visual + performance pass

**Files:** none (verification only).

- [ ] **Step 14.1: Build release config + launch**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -configuration Release \
  -destination 'platform=macOS' build 2>&1 | tail -5
open -a $(find ~/Library/Developer/Xcode/DerivedData -name 'Nusto.app' -print -quit)
```

- [ ] **Step 14.2: Run the visual checklist against the spec's Obsidian reference**

Side-by-side with the spec's Obsidian screenshots, verify each:

- [ ] Background relationship web is visible at rest (faint gray, all edges)
- [ ] Hub nodes are visibly larger than leaves (sqrt scaling)
- [ ] No source-colour tinting — pure grayscale
- [ ] Focus (hover/select) turns the focal node purple; incident edges turn purple
- [ ] Cluster glow halos are gone (no faint blobs behind clusters)
- [ ] Idle graph is fully still (no breathing wobble)
- [ ] Pan/zoom: scroll wheel zooms around cursor; trackpad pinch works; drag-on-empty pans
- [ ] Labels: invisible at zoom < 0.6; focused only between 0.6–1.0; +hubs between 1.0–1.8; all at ≥ 1.8
- [ ] Reveal animation: orbital loader → nodes fly out from centre → edges trace in
- [ ] ⌘0 / toolbar Fit re-centres and re-scales correctly

- [ ] **Step 14.3: Sanity perf check with a large vault**

If a 1k+ node corpus is available, open it and verify:

- Frame rate is smooth (no visible jank during zoom/pan)
- Activity Monitor shows < 25% CPU on Nusto.app at rest

If frame rate is poor:
- Check that `largeGraphThreshold`-style throttles haven't been re-introduced
- Verify Barnes-Hut is actually being used (set a breakpoint in `tick`'s tree construction)
- Consider lowering `tickRate` to 1/15 for very large graphs (left as a follow-up if needed)

- [ ] **Step 14.4: Final commit (only if any tweaks were made)**

If the checklist surfaced a small fix (e.g. label offset off by 1pt), make the fix in its own commit. If nothing needed changing, skip this step.

```bash
# example:
git add Sources/Atlas/UI/GraphLabelOverlay.swift
git commit -m "fix(atlas-graph): label vertical offset matches sqrt-scaled radius

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>"
```

---

## Done definition

- All tests under `NustoTests` pass (`xcodebuild test`).
- App launches; atlas overlay renders via Metal; all checklist items in Task 14.2 verified.
- No leftover references to `ForceDirectedLayout`, `NodeView`, or `EdgeRenderer` in `Sources/` or `Tests/`.
- Spec's "Files touched" + "Deleted" lists match the actual diff.
- Git log shows ~13 atomic commits matching task boundaries.

