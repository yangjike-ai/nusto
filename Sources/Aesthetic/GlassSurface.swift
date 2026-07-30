// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// Unified Liquid Glass surface for floating UI (modals, toasts, bars).
///
/// Three branches, matching `SidebarStatusPopoverShell` / `FrostedPopover`:
/// - Reduce Transparency on: solid `Palette.surface` (or a solid tint).
/// - macOS 26+: `.glassEffect` Liquid Glass, which samples the window
///   content beneath the surface.
/// - macOS 13–25: `NSVisualEffectView` `.hudWindow` blended `.withinWindow`
///   — never `.behindWindow`, which skips in-window content and samples the
///   desktop, turning surfaces white over light wallpapers.
///
/// Borders and shadows stay per-component (they vary); apply them after
/// this modifier. The app appearance is pinned to darkAqua (see
/// `NustoApp.runAppKitApp`), so the glass always renders dark.
struct GlassSurface: ViewModifier {
    var cornerRadius: CGFloat = 10
    /// Optional semantic tint (e.g. red for failure states). Keep opacity
    /// low so the glass stays transparent.
    var tint: Color? = nil

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background {
                ZStack {
                    shape.fill(Palette.surface)
                    if let tint { shape.fill(tint) }
                }
            }
        } else if #available(macOS 26.0, *) {
            if let tint {
                content.glassEffect(.regular.tint(tint), in: shape)
            } else {
                content.glassEffect(.regular, in: shape)
            }
        } else {
            content
                .background {
                    ZStack {
                        VisualEffect(material: .hudWindow, blending: .withinWindow)
                        if let tint { tint }
                    }
                }
                .clipShape(shape)
        }
    }
}

extension View {
    func glassSurface(cornerRadius: CGFloat = 10, tint: Color? = nil) -> some View {
        modifier(GlassSurface(cornerRadius: cornerRadius, tint: tint))
    }
}
