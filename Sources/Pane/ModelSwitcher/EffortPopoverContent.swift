// Sources/Pane/ModelSwitcher/EffortPopoverContent.swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

struct EffortPopoverContent: View {
    let currentLevel: String?
    let currentModelLabel: String?
    let onPick: (String) -> Void

    var body: some View {
        FrostedPopover {
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider().opacity(0.06).padding(.vertical, 6)
                let support = ModelOptions.effortSupport(for: currentModelLabel)
                ForEach(ModelOptions.effortLevels, id: \.name) { lvl in
                    EffortRow(name: lvl.name,
                              description: lvl.description,
                              isCurrent: lvl.name == currentLevel,
                              isDisabled: isDisabled(level: lvl.name, support: support),
                              onTap: { onPick(lvl.name) })
                }
            }
            .frame(width: 240, alignment: .leading)
        }
    }

    private func isDisabled(level: String, support: ModelOptions.EffortSupport) -> Bool {
        switch support {
        case .full: return false
        case .noXhigh: return level == "xhigh"
        case .none:
            // Effort popover should rarely be reachable when support is .none
            // (footer hides the segment), but if it is — only `auto` enabled.
            return level != "auto"
        }
    }

    private var header: some View {
        HStack {
            Text(String(localized: "pane.effortPopover.title"))
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.8)
                .textCase(.uppercase)
                .foregroundColor(Palette.purpleClaude)
            Text(currentModelLabel.map { "/ \($0)" } ?? "")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
            Spacer()
        }
    }
}

private struct EffortRow: View {
    let name: String
    let description: String?
    let isCurrent: Bool
    let isDisabled: Bool
    let onTap: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            if isCurrent {
                Text("●")
                    .foregroundColor(Palette.purpleClaude)
                    .font(.system(size: 7))
            }
            Text(name)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(rowColor())
            Spacer()
            if let d = description {
                Text(d)
                    .font(.system(size: 10.5))
                    .foregroundColor(isDisabled ? Color.gray.opacity(0.4) : .secondary)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 5)
        .background(hovering && !isDisabled ? Color.white.opacity(0.06) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 && !isDisabled }
        .onTapGesture {
            guard !isDisabled else { return }
            onTap()
        }
        .help(isDisabled ? (description ?? String(localized: "pane.effortPopover.notSupported")) : "")
    }

    private func rowColor() -> Color {
        if isDisabled { return Color.gray.opacity(0.5) }
        if isCurrent { return Palette.purpleClaude }
        return .primary
    }
}
