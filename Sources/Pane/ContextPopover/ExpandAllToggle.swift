// Sources/Pane/ContextPopover/ExpandAllToggle.swift
import SwiftUI

/// Single-button toggle. `allExpanded` is the parent's binding; flipping
/// it cascades to every category section in the context popover.
struct ExpandAllToggle: View {
    @Binding var allExpanded: Bool
    @State private var hovering = false

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.10)) { allExpanded.toggle() }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovering
                          ? Color(red: 199/255, green: 155/255, blue: 255/255).opacity(0.18)
                          : Color.white.opacity(0.04))
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(hovering
                                  ? Color(red: 199/255, green: 155/255, blue: 255/255).opacity(0.30)
                                  : Color.white.opacity(0.08),
                                  lineWidth: 1)
                ToggleIcon(expanded: allExpanded)
                    .frame(width: 12, height: 12)
            }
            .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(allExpanded ? "Collapse all" : "Expand all")
    }
}
