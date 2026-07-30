// Sources/Pane/Subagent/SubagentPopoverContent.swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

struct SubagentPopoverContent: View {
    @ObservedObject var store: SubagentRunStore

    var body: some View {
        FrostedPopover {
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider().opacity(0.06).padding(.vertical, 6)
                ScrollView { rows }
                    .frame(maxHeight: 280)
            }
        }
    }

    private var header: some View {
        HStack {
            Text(String(localized: "pane.subagent.title"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(Palette.purpleClaude)
                .tracking(0.8)
                .textCase(.uppercase)
            Spacer()
            if store.runningCount > 0 {
                Text(String(format: String(localized: "pane.subagent.running"), store.runningCount))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
            }
        }
    }

    private var rows: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { ctx in
            VStack(spacing: 0) {
                ForEach(store.runs) { run in
                    SubagentRow(run: run, now: ctx.date)
                }
            }
        }
    }
}
