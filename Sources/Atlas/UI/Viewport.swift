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
/// origin top-left. `offset` is in **screen-space (points)**, not
/// layout-space — pan adds a raw screen-delta directly to `offset`.
///
///     screen = layout * scale + viewportCenter + offset
///     layout = (screen - viewportCenter - offset) / scale
///
/// `zoom(by:around:in:)` adjusts `offset` after a scale change so the
/// screen-anchor pixel stays put (see derivation inside that method).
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
        scale = newScale
        let layoutAfter = layoutFromScreen(screenAnchor, viewport: viewport)
        // Anchor invariance: we want layoutFromScreen(anchor) to return
        // the same value after the scale change. Solving
        //   (anchor - vCenter - offsetOld)/scaleOld
        //     == (anchor - vCenter - offsetNew)/scaleNew
        // for offsetNew gives
        //   offsetNew - offsetOld = (layoutAfter - layoutBefore) * scaleNew
        // where layoutBefore and layoutAfter are layoutFromScreen(anchor)
        // under the OLD and NEW scale respectively (offset unchanged
        // between the two reads, because we mutate scale first then offset).
        // The sign is load-bearing — flipping it doubles the drift
        // instead of cancelling it.
        offset.x += CGFloat(layoutAfter.x - layoutBefore.x) * newScale
        offset.y += CGFloat(layoutAfter.y - layoutBefore.y) * newScale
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
        let cx = CGFloat((minX + maxX) / 2)
        let cy = CGFloat((minY + maxY) / 2)
        offset = CGPoint(x: -cx * s, y: -cy * s)
    }

    /// Renderer-side uniform payload (also defined in MetalTypes.swift; this
    /// mirror keeps the SwiftUI side type-clean).
    func uniforms(viewport: CGSize) -> (origin: SIMD2<Float>, scale: Float) {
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
