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
