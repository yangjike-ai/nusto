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
    let fitPulse: Bool

    @StateObject private var viewport = Viewport()
    @State private var hoveredNodeId: UUID?
    @State private var cachedNodeDegrees: [UUID: Int] = [:]
    /// Cached text-frame size per node, in screen points. Recomputed only
    /// when nodes/edges change (since font size depends on degree). Used
    /// by `nodeUnderLabel` to avoid an `NSAttributedString.size()` call
    /// per node on every mouseMoved event.
    @State private var cachedLabelSizes: [UUID: CGSize] = [:]
    /// Subset of `store.nodes` that pass `GraphLabelOverlay.isVisible` at
    /// the current scale/focus. Refreshed only on scale / focus / data
    /// changes — saves N predicate evals × 30 Hz inside the label ForEach.
    @State private var visibleLabelNodes: [MemoryNode] = []
    @State private var dragAnchor: (id: UUID, origin: CGPoint)?
    @State private var lastDragScreen: CGPoint?
    @State private var hasFitted = false
    @State private var viewportSize: CGSize = .zero

    init(
        store: MemoryStore,
        selectedNodeId: Binding<UUID?>,
        visibleNodeIds: Set<UUID> = [],
        reduceMotion: Bool = false,
        revealProgress: Double = 1,
        edgesOpacity: Double = 1,
        showLoadingIndicator: Bool = false,
        fitPulse: Bool = false
    ) {
        self.store = store
        self.engine = store.engine
        self._selectedNodeId = selectedNodeId
        self.visibleNodeIds = visibleNodeIds
        self.reduceMotion = reduceMotion
        self.revealProgress = revealProgress
        self.edgesOpacity = edgesOpacity
        self.showLoadingIndicator = showLoadingIndicator
        self.fitPulse = fitPulse
    }

    var body: some View {
        GeometryReader { geo in
            let focusId = hoveredNodeId ?? selectedNodeId
            let neighbourSet = neighbours(of: focusId)
            let dimmedSet = computeDimmed()
            ZStack {
                Color.clear
                    .onAppear { viewportSize = geo.size }
                    .onChange(of: geo.size) { viewportSize = $0 }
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
                        visibleNodes: visibleLabelNodes,
                        degrees: cachedNodeDegrees,
                        focusedId: focusId,
                        neighbours: neighbourSet,
                        viewport: viewport,
                        viewportSize: geo.size)
                    // Accessibility: a transparent button per node so
                    // VoiceOver can read names and trigger select. Capped
                    // at ≤ 200 nodes for VoiceOver responsiveness, AND
                    // gated on `scale >= 0.6` (the same threshold below
                    // which labels disappear) — at low zoom per-node a11y
                    // doesn't help VoiceOver users and the 200 SwiftUI
                    // Button instances would re-position every physics
                    // tick for no benefit.
                    if store.nodes.count <= 200 && viewport.scale >= 0.6 {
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
                                    .opacity(0.001)
                                }
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }
            }
            .background(Color.clear)
            .onAppear {
                refreshCaches(geo: geo.size)
                refreshVisibleLabels()
            }
            .onChange(of: store.nodes) { _ in
                refreshCaches(geo: geo.size)
                refreshVisibleLabels()
            }
            .onChange(of: store.edges) { _ in
                refreshCaches(geo: geo.size)
                refreshVisibleLabels()
            }
            .onChange(of: viewport.scale) { _ in refreshVisibleLabels() }
            .onChange(of: hoveredNodeId) { _ in refreshVisibleLabels() }
            .onChange(of: selectedNodeId) { _ in refreshVisibleLabels() }
            .onChange(of: fitPulse) { _ in
                let pts = engine.positions.values.map {
                    SIMD2<Float>(Float($0.x), Float($0.y))
                }
                viewport.fit(positions: pts, viewport: viewportSize, padding: 60)
            }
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

        var labelSizes: [UUID: CGSize] = [:]
        labelSizes.reserveCapacity(store.nodes.count)
        for node in store.nodes {
            let degree = degrees[node.id] ?? 0
            let fontSize = 9 + log2(CGFloat(degree + 1))
            let size = NSAttributedString(
                string: node.displayName,
                attributes: [.font: NSFont.systemFont(ofSize: fontSize)]
            ).size()
            // GraphLabelOverlay caps the label frame at maxWidth: 200.
            labelSizes[node.id] = CGSize(width: min(size.width, 200), height: size.height)
        }
        cachedLabelSizes = labelSizes

        if !hasFitted && !engine.positions.isEmpty {
            var fitPoints: [SIMD2<Float>] = []
            fitPoints.reserveCapacity(engine.positions.count)
            for (_, p) in engine.positions {
                fitPoints.append(SIMD2(Float(p.x), Float(p.y)))
            }
            viewport.fit(positions: fitPoints, viewport: geo, padding: 60)
            hasFitted = true
        }
    }

    /// Build a HitTester from the engine's *current* positions. Rebuilt
    /// on every mouse event because the engine continues to tick (and
    /// drag/pin updates) after the node set is set — caching the tester
    /// once made clicks miss whenever a dot had drifted out of its
    /// original cell, which is exactly when the user notices.
    private func currentHitTester() -> HitTester {
        var positions: [UUID: SIMD2<Float>] = [:]
        var radii: [UUID: Float] = [:]
        positions.reserveCapacity(engine.positions.count)
        radii.reserveCapacity(engine.positions.count)
        for (id, p) in engine.positions {
            positions[id] = SIMD2(Float(p.x), Float(p.y))
            let d = cachedNodeDegrees[id] ?? 0
            radii[id] = 2 + sqrt(Float(d)) * 1.6
        }
        return HitTester(positions: positions, radii: radii)
    }

    /// Recompute which node labels pass the visibility threshold at the
    /// current zoom + focus state. Cheap (O(N) predicate) but only fires
    /// on the inputs that can actually flip the result; the label overlay
    /// then ForEach's over this pre-filtered list.
    private func refreshVisibleLabels() {
        let focusId = hoveredNodeId ?? selectedNodeId
        let neighbourSet = neighbours(of: focusId)
        let scale = viewport.scale
        visibleLabelNodes = store.nodes.filter { node in
            GraphLabelOverlay.isVisible(
                id: node.id, degree: cachedNodeDegrees[node.id] ?? 0,
                scale: scale, focusedId: focusId, neighbours: neighbourSet
            )
        }
    }

    private func neighbours(of focus: UUID?) -> Set<UUID> {
        guard let focus else { return [] }
        // Pre-built adjacency on MemoryStore — O(1) lookup instead of the
        // O(E) scan that fired 3× per node click (body, refreshVisibleLabels,
        // nodeUnderLabel).
        return store.adjacency[focus] ?? []
    }

    private func computeDimmed() -> Set<UUID> {
        guard !visibleNodeIds.isEmpty else { return [] }
        let all = Set(store.nodes.map { $0.id })
        return all.subtracting(visibleNodeIds)
    }

    // MARK: - Event handlers

    private func handleMouseDown(at screen: CGPoint, viewport size: CGSize) {
        // No-op; click vs drag resolved on up/dragged.
    }

    private func handleMouseUp(at screen: CGPoint, viewport size: CGSize) {
        if let id = nodeIdForPointer(at: screen, viewport: size) {
            selectedNodeId = id
        }
    }

    private func handleMouseMoved(at screen: CGPoint, viewport size: CGSize) {
        if screen.x < 0 { hoveredNodeId = nil; return }
        hoveredNodeId = nodeIdForPointer(at: screen, viewport: size)
    }

    /// Click/hover target: the dot itself, OR the rendered label below it.
    /// A 12-px screen-space slop is added to the disk match because dots
    /// render as small as 1.2 px at low zoom — exact-disk hits are nearly
    /// impossible to aim. Drag deliberately stays strict (no slop) so
    /// near-misses pan the canvas instead of flinging a node.
    private func nodeIdForPointer(at screen: CGPoint, viewport size: CGSize) -> UUID? {
        let layout = viewport.layoutFromScreen(screen, viewport: size)
        let slopLayout = Float(12.0 / max(viewport.scale, 0.01))
        if let id = currentHitTester().node(at: layout, minRadius: slopLayout) { return id }
        return nodeUnderLabel(at: screen, viewport: size)
    }

    /// Screen-space scan over visible labels. Mirrors `GraphLabelOverlay`'s
    /// visibility threshold + position math, then hit-tests against the
    /// label rect using pre-measured sizes from `cachedLabelSizes` — the
    /// raw `NSAttributedString.size()` calls used to dominate mouseMoved
    /// at ~60 Hz on graphs with hundreds of nodes.
    private func nodeUnderLabel(at screen: CGPoint, viewport size: CGSize) -> UUID? {
        let focusId = hoveredNodeId ?? selectedNodeId
        let neighbourSet = neighbours(of: focusId)
        let scale = viewport.scale
        var best: (UUID, CGFloat)?
        for node in store.nodes {
            let degree = cachedNodeDegrees[node.id] ?? 0
            guard GraphLabelOverlay.isVisible(
                id: node.id, degree: degree, scale: scale,
                focusedId: focusId, neighbours: neighbourSet
            ) else { continue }
            guard let p = engine.positions[node.id],
                  let textSize = cachedLabelSizes[node.id] else { continue }
            let nodeScreen = viewport.screenFromLayout(
                SIMD2<Float>(Float(p.x), Float(p.y)), viewport: size)
            let yOffset = GraphLabelOverlay.labelYOffset(degree: degree, scale: scale)
            let halfWidth = textSize.width / 2
            let halfHeight = textSize.height / 2 + 1
            let dx = screen.x - CGFloat(nodeScreen.x)
            let dy = screen.y - (CGFloat(nodeScreen.y) + yOffset)
            if abs(dx) <= halfWidth, abs(dy) <= halfHeight {
                let dist = hypot(dx, dy)
                if best == nil || dist < best!.1 { best = (node.id, dist) }
            }
        }
        return best?.0
    }

    private func handleDrag(at screen: CGPoint,
                            phase: GraphDragPhase,
                            viewport size: CGSize) {
        let layout = viewport.layoutFromScreen(screen, viewport: size)
        switch phase {
        case .began:
            if let id = currentHitTester().node(at: layout) {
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

    private func handleScroll(dy: CGFloat, anchor: CGPoint, viewport size: CGSize) {
        let factor = exp(-dy)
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
