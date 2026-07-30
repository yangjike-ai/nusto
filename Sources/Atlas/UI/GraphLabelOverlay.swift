// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI
import simd

struct GraphLabelOverlay: View {
    let positions: [UUID: CGPoint]
    /// Pre-filtered to `isVisible` by the parent. Iterating the full node
    /// list inside the ForEach (with a per-iteration `isVisible` guard)
    /// burned cycles per @Published position tick — ~N predicate calls
    /// plus N conditional view evaluations × 30 Hz.
    let visibleNodes: [MemoryNode]
    let degrees: [UUID: Int]
    let focusedId: UUID?
    let neighbours: Set<UUID>
    @ObservedObject var viewport: Viewport
    let viewportSize: CGSize

    var body: some View {
        ZStack {
            ForEach(visibleNodes) { node in
                if let p = positions[node.id] {
                    let layoutPoint = SIMD2<Float>(Float(p.x), Float(p.y))
                    let screen = viewport.screenFromLayout(layoutPoint, viewport: viewportSize)
                    Text(node.displayName)
                        .font(.system(size: 9 + log2(CGFloat((degrees[node.id] ?? 0) + 1))))
                        .foregroundColor(Color(red: 218/255, green: 220/255, blue: 223/255))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 200)
                        .fixedSize()
                        .position(x: screen.x,
                                  y: screen.y + Self.labelYOffset(
                                      degree: degrees[node.id] ?? 0,
                                      scale: viewport.scale))
                        .opacity(Self.opacity(scale: viewport.scale,
                                              isFocused: node.id == focusedId,
                                              isNeighbour: neighbours.contains(node.id),
                                              degree: degrees[node.id] ?? 0))
                        .allowsHitTesting(false)
                }
            }
        }
        // Clip labels to the graph viewport so they don't bleed into the
        // sidebar or right margin when nodes sit near the edge.
        .frame(width: viewportSize.width, height: viewportSize.height)
        .clipped()
        .allowsHitTesting(false)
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

    /// Place label below the dot. The dot's on-screen radius is
    /// `unscaledRadius * viewport.scale` (then shader-clamped to [1.2, 60]),
    /// so the label offset must use the same scaled+clamped value or it
    /// either overlaps the dot at high zoom or floats off at low zoom.
    static func labelYOffset(degree: Int, scale: CGFloat) -> CGFloat {
        let unscaled = 2 + sqrt(CGFloat(degree)) * 1.6
        let clamped = min(max(unscaled * scale, 1.2), 60)
        return clamped + 6   // small gap below the rendered disk
    }
}
