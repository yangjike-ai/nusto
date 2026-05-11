// Sources/Pane/ModelSwitcher/ModelPopoverContent.swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

struct ModelPopoverContent: View {
    let currentAlias: String?       // best-effort match of pane's current model
    let onPick: (String) -> Void

    @State private var moreOpen: Bool = false

    var body: some View {
        FrostedPopover {
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider().opacity(0.06).padding(.vertical, 6)
                ForEach(ModelOptions.primaryModels, id: \.alias) { m in
                    ModelRow(alias: m.alias,
                             description: m.description,
                             isCurrent: m.alias == currentAlias,
                             onTap: { onPick(m.alias) })
                }
                DisclosureGroup(isExpanded: $moreOpen) {
                    ForEach(ModelOptions.extendedModels, id: \.alias) { m in
                        ModelRow(alias: m.alias,
                                 description: m.description,
                                 isCurrent: m.alias == currentAlias,
                                 onTap: { onPick(m.alias) })
                    }
                } label: {
                    Text(String(localized: "pane.modelPopover.moreAliases"))
                        .font(.system(size: 11))
                        .foregroundColor(Palette.purpleClaude.opacity(0.7))
                }
                .tint(Palette.purpleClaude)
                .padding(.top, 4)
            }
            .frame(width: 240, alignment: .leading)
        }
    }

    private var header: some View {
        HStack {
            Text(String(localized: "pane.modelPopover.title"))
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.8)
                .textCase(.uppercase)
                .foregroundColor(Palette.purpleClaude)
            Text("/ Claude Code")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
            Spacer()
        }
    }
}

private struct ModelRow: View {
    let alias: String
    let description: String
    let isCurrent: Bool
    let onTap: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            if isCurrent {
                Text("●")
                    .foregroundColor(Palette.purpleClaude)
                    .font(.system(size: 7))
            }
            Text(alias)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(isCurrent ? Palette.purpleClaude : .primary)
            Spacer()
            Text(description)
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 5)
        .background(hovering ? Color.white.opacity(0.06) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onTap)
    }
}
