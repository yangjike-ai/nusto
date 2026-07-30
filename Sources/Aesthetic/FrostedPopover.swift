// Sources/Aesthetic/FrostedPopover.swift
import SwiftUI
import AppKit

/// Frosted popover container shared by the subagent, redesigned context,
/// and model/effort popovers. Background: Liquid Glass on macOS 26+,
/// NSVisualEffectView's `.hudWindow` material blended `.withinWindow` on
/// macOS 13–25, and a solid `Palette.surface` fallback when the system
/// Reduce Transparency setting is on. A 1pt translucent border and soft
/// drop shadow apply in all modes.
struct FrostedPopover<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
    }

    var body: some View {
        if reduceTransparency {
            base
                .background(shape.fill(Palette.surface))
                .overlay(border)
                .shadow(color: .black.opacity(0.55), radius: 30, x: 0, y: 22)
        } else if #available(macOS 26.0, *) {
            // Liquid Glass. The app appearance is pinned to darkAqua (see
            // NustoApp.runAppKitApp), so the glass always renders dark.
            base
                .glassEffect(.regular, in: shape)
                .overlay(border)
                .shadow(color: .black.opacity(0.55), radius: 30, x: 0, y: 22)
        } else {
            // .withinWindow, not .behindWindow: the popover floats over the
            // terminal panel, so the material must sample in-window content.
            // .behindWindow skips the window and samples the desktop, which
            // made the popover turn white over light wallpapers.
            base
                .background(VisualEffect(material: .hudWindow, blending: .withinWindow))
                .overlay(border)
                .clipShape(shape)
                .shadow(color: .black.opacity(0.55), radius: 30, x: 0, y: 22)
        }
    }

    private var base: some View {
        content()
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
    }

    private var border: some View {
        shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
    }
}

struct VisualEffect: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blending: NSVisualEffectView.BlendingMode
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blending
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blending
    }
}
