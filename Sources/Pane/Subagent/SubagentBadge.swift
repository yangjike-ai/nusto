// Sources/Pane/Subagent/SubagentBadge.swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

struct SubagentBadge: View {
    let runningCount: Int
    let totalCount: Int

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Text("⚙")
                .font(.system(size: 10))
            if runningCount > 0 {
                Text("\(runningCount)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .monospacedDigit()
            } else if totalCount > 0 {
                Text("·")
                    .font(.system(size: 10.5, design: .monospaced))
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .foregroundColor(Palette.purpleClaude)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Palette.purpleClaude.opacity(hovering ? 0.20 : 0.10))
        )
        .onHover { hovering = $0 }
        .help(String(format: String(localized: "pane.subagent.tooltip"), runningCount, totalCount))
    }
}
