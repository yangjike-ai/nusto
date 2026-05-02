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

struct AtlasDetailPanel: View {
    @ObservedObject var store: MemoryStore
    let selectedNodeId: UUID?

    var body: some View {
        if let id = selectedNodeId, let node = store.nodes.first(where: { $0.id == id }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(node.displayName)
                        .font(Typography.body.weight(.bold))
                        .foregroundColor(.white)

                    HStack(spacing: 6) {
                        LetterformTag(node.source.label.uppercased(),
                                       color: node.source.color, style: .chip)
                        if let cwd = node.projectCwd {
                            Text((cwd as NSString).lastPathComponent)
                                .font(Typography.tag)
                                .foregroundColor(Palette.subtleText)
                        }
                    }

                    Divider().background(Palette.subtleText)

                    Text(node.content)
                        .font(Typography.body)
                        .foregroundColor(Palette.foreground)
                        .textSelection(.enabled)

                    Divider().background(Palette.subtleText)

                    metaRows(node)

                    actionsRow(node)
                }
                .padding(14)
            }
            .frame(width: 280)
            .background(Palette.background)
        } else {
            VStack(spacing: 8) {
                Text("◢◤")
                    .font(.title)
                    .foregroundColor(Palette.cyan.opacity(0.5))
                Text("Select a memory")
                    .font(Typography.body)
                    .foregroundColor(Palette.subtleText)
            }
            .frame(width: 280)
            .frame(maxHeight: .infinity)
            .background(Palette.background)
        }
    }

    private func metaRows(_ node: MemoryNode) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            row("hits · 7d", "\(node.hitCount)")
            row("char count", "\(node.charCount)")
            row("modified", node.modifiedAt.formatted(date: .abbreviated, time: .omitted))
            if node.pinned { row("pinned", "yes", color: Palette.cyan) }
        }
    }

    private func row(_ key: String, _ val: String, color: Color = Palette.foreground) -> some View {
        HStack {
            Text(key).foregroundColor(Palette.subtleText)
            Spacer()
            Text(val).foregroundColor(color)
        }
        .font(Typography.body)
    }

    private func actionsRow(_ node: MemoryNode) -> some View {
        HStack(spacing: 8) {
            Button(node.pinned ? "Unpin" : "Pin") { /* TODO: persist pin */ }
            Button("Edit") {
                NSWorkspace.shared.open(URL(fileURLWithPath: node.filePath))
            }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: node.filePath)])
            }
        }
        .buttonStyle(.borderless)
        .foregroundColor(Palette.cyan)
        .font(Typography.tag)
    }
}
