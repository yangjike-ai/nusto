// Sources/Aesthetic/FrostedPopover.swift
import SwiftUI
import AppKit

/// Frosted popover container shared by the subagent, redesigned context,
/// and model/effort popovers. Uses NSVisualEffectView's `.hudWindow`
/// material with a 1pt translucent border and soft drop shadow.
struct FrostedPopover<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        content()
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(VisualEffect(material: .hudWindow, blending: .behindWindow))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.55), radius: 30, x: 0, y: 22)
    }
}

private struct VisualEffect: NSViewRepresentable {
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
