// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import SwiftUI

struct QuotaPopover: View {
    let snapshot: QuotaSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let c = snapshot.claude {
                VStack(alignment: .leading, spacing: 6) {
                    Text("CLAUDE")
                        .font(Typography.sectionLabel)
                        .foregroundColor(Palette.purpleClaude)
                        .tracking(LetterSpacing.sectionLabel)
                    if let fh = c.fiveHour {
                        usageRow(label: "5-hour", pct: fh.usedPercentage, resets: fh.resetsAt)
                    }
                    if let sd = c.sevenDay {
                        usageRow(label: "7-day", pct: sd.usedPercentage, resets: sd.resetsAt)
                    }
                }
            }

            if let cx = snapshot.codex {
                VStack(alignment: .leading, spacing: 6) {
                    Text("CODEX")
                        .font(Typography.sectionLabel)
                        .foregroundColor(Palette.blueCodex)
                        .tracking(LetterSpacing.sectionLabel)
                    ForEach(cx.windows, id: \.key) { w in
                        usageRow(label: w.label, pct: w.usedPercentage, resets: w.resetsAt)
                    }
                }
            }

            Divider().background(Palette.subtleText)

            Button("Open Settings → Quota") {
                NSApp.sendAction(NSSelectorFromString("showSettingsWindow:"), to: nil, from: nil)
            }
            .buttonStyle(.borderless)
            .foregroundColor(Palette.cyan)
        }
        .padding(16)
        .frame(minWidth: 280)
        .background(Palette.background)
    }

    private func usageRow(label: String, pct: Double, resets: Date?) -> some View {
        HStack {
            Text(label).foregroundColor(Palette.subtleText)
            Spacer()
            Text("\(Int(pct.rounded()))%")
                .foregroundColor(pct >= QuotaThresholds.redPercentage ? Palette.alertRed : Palette.success)
            if let resets {
                Text("· resets \(formattedReset(resets))")
                    .foregroundColor(Palette.mutedText)
                    .font(Typography.tag)
            }
        }
        .font(Typography.body)
    }

    private func formattedReset(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}
