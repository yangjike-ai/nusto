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
    let onScroll:     (CGFloat, CGPoint) -> Void
    let onMagnify:    (CGFloat, CGPoint) -> Void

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
        // On-demand drawing: `draw(in:)` only runs when `updateNSView`
        // calls `setNeedsDisplay`. Without these flags MTKView would tick
        // 60 Hz forever — rebuilding both GPU buffers each frame even with
        // a fully-settled graph and a still cursor. We *want* MTKView idle
        // when no SwiftUI state has changed.
        mtk.isPaused = true
        mtk.enableSetNeedsDisplay = true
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
        renderer.positions = store.engine.positions
        renderer.nodes = store.nodes
        renderer.edges = store.edges
        renderer.showSimilarityEdges = store.showSimilarityEdges
        renderer.degrees = degrees
        renderer.focusedId = focusedId
        renderer.neighbours = neighbours
        renderer.dimmed = dimmed
        let viewSize = mtk.bounds.size
        let uni = viewport.uniforms(viewport: viewSize)
        renderer.viewportUniforms = ViewportUniforms(
            origin: uni.origin,
            scale:  uni.scale,
            viewportSize: SIMD2(Float(viewSize.width), Float(viewSize.height)),
            revealProgress: Float(revealProgress),
            edgesOpacity:   Float(edgesOpacity))
        mtk.setNeedsDisplay(mtk.bounds)
    }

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

    override var isFlipped: Bool { true }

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
        let k: CGFloat = event.hasPreciseScrollingDeltas ? 0.01 : 0.05
        callbacks?.onScroll(dy * k, p)
    }

    override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        callbacks?.onMagnify(event.magnification, p)
    }

    override var acceptsFirstResponder: Bool { true }

    /// Clicks land on the host (not the MTKView subview). Without this,
    /// NSView's default hitTest returns the deepest descendant — the
    /// MTKView — whose default mouseDown does nothing, so our event
    /// callbacks never fire. Collapsing the hit to self lets all our
    /// overrides above receive their events.
    override func hitTest(_ point: NSPoint) -> NSView? {
        return super.hitTest(point) == nil ? nil : self
    }

    /// Accept click-through so the first click on an inactive window
    /// selects a node instead of being eaten by the activation.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
