// Sources/Pane/Subagent/SubagentRow.swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

struct SubagentRow: View {
    let run: SubagentRun
    let now: Date    // injected so a TimelineView parent can drive 1s repaints

    var body: some View {
        HStack(spacing: 7) {
            statusIcon
                .frame(width: 12, alignment: .center)
            Text(run.type)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(Palette.purpleClaude)
            Text("[\(run.modelLabel)]")
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(.secondary)
            Text(run.description)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(run.description)
            Spacer(minLength: 6)
            Text(formatDuration(run.durationSeconds(now: now)))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .opacity(run.status == .failed ? 0.6 : 1.0)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch run.status {
        case .done:
            Text("✓")
                .foregroundColor(Color(red: 109/255, green: 217/255, blue: 122/255))
                .font(.system(size: 11, weight: .bold))
        case .failed:
            Text("×")
                .foregroundColor(Color(red: 255/255, green: 92/255, blue: 79/255))
                .font(.system(size: 12, weight: .bold))
        case .running:
            PulsingPurpleArrow()
        }
    }

    private func formatDuration(_ secs: Int) -> String {
        if secs < 60 { return "\(secs)s" }
        let m = secs / 60
        let s = secs % 60
        return "\(m)m \(s)s"
    }
}

private struct PulsingPurpleArrow: View {
    @State private var on = true
    var body: some View {
        Text("⟳")
            .font(.system(size: 11, weight: .bold))
            .foregroundColor(Color(red: 102/255, green: 146/255, blue: 255/255))
            .opacity(on ? 1.0 : 0.4)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                    on.toggle()
                }
            }
    }
}
