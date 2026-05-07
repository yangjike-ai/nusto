// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI
import AppKit

/// Footer branch chip — icon + name + ahead/behind + click to copy.
/// Color tracks BranchState (icon + name share one tint).
struct BranchChip: View {
    let snap: GitInfo.Snapshot
    let onCopy: (String) -> Void

    @State private var hovered = false

    private static let aheadColor  = Color(red: 130/255, green: 210/255, blue: 255/255)  // #82d2ff
    private static let behindColor = Color(red: 255/255, green: 138/255, blue: 138/255)  // #ff8a8a

    var body: some View {
        let tint = snap.state.color
        HStack(spacing: 4) {
            BranchIcon(color: tint)
            Text(snap.branch ?? "?")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(tint)
            if snap.hasUpstream {
                if snap.ahead > 0 {
                    Text("↑\(snap.ahead)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(Self.aheadColor)
                }
                if snap.behind > 0 {
                    Text("↓\(snap.behind)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(Self.behindColor)
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(hovered ? Color.white.opacity(0.06) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture {
            if let name = snap.branch, !name.isEmpty {
                onCopy(name)
            }
        }
    }
}
