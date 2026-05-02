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

@MainActor
final class PaletteHostController: ObservableObject {
    @Published var isVisible: Bool = false
    @Published var query: String = ""
    @Published var prefix: Prefix = .all

    enum Prefix: String { case all, memory, context, pane }

    func updateFromQuery(_ q: String) {
        if q.hasPrefix("memory:") {
            prefix = .memory
            query = String(q.dropFirst("memory:".count)).trimmingCharacters(in: .whitespaces)
        } else if q.hasPrefix("context:") {
            prefix = .context
            query = String(q.dropFirst("context:".count)).trimmingCharacters(in: .whitespaces)
        } else if q.hasPrefix("pane:") {
            prefix = .pane
            query = String(q.dropFirst("pane:".count)).trimmingCharacters(in: .whitespaces)
        } else {
            prefix = .all
            query = q
        }
    }
}

struct PaletteHostView: View {
    @ObservedObject var host: PaletteHostController
    @EnvironmentObject var appModel: AppModel
    @State private var inputText: String = ""

    var body: some View {
        VStack(spacing: 0) {
            inputField
            resultsArea
        }
        .frame(width: 600)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Palette.background.opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Palette.cyan.opacity(0.3), lineWidth: 1)
                )
        )
    }

    private var inputField: some View {
        HStack {
            Text(host.prefix == .all ? "" : "\(host.prefix.rawValue):")
                .foregroundColor(Palette.cyan)
            TextField("memory: ... · context: ... · pane: ...", text: $inputText)
                .textFieldStyle(.plain)
                .onChange(of: inputText) { new in host.updateFromQuery(new) }
            Spacer()
            Text("ESC").foregroundColor(Palette.subtleText)
        }
        .padding(12)
        .background(Color.white.opacity(0.02))
    }

    @ViewBuilder
    private var resultsArea: some View {
        switch host.prefix {
        case .memory:
            let hits = MemoryPaletteRouter.search(query: host.query, in: appModel.memoryStore)
            ScrollView {
                ForEach(hits) { hit in
                    Button {
                        // jump to atlas with selection
                        NotificationCenter.default.post(name: .nustoToggleAtlasFullMode, object: nil)
                    } label: {
                        HStack {
                            LetterformTag(hit.node.source.label.uppercased(),
                                           color: hit.node.source.color, style: .chip)
                            Text(hit.node.displayName)
                                .foregroundColor(Palette.foreground)
                            Spacer()
                            Text("\(hit.node.hitCount) hits")
                                .foregroundColor(Palette.subtleText)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxHeight: 360)

        case .context:
            // Plan 4 supplied ContextRouter; we render its results
            // (Wire when integrating.)
            Text("context: routing — see Plan 4 ContextRouter")
                .padding()

        case .pane:
            Text("pane: routing — TODO Plan 5.1")
                .padding()

        case .all:
            Text("Type a prefix: memory: / context: / pane:")
                .padding()
                .foregroundColor(Palette.subtleText)
        }
    }
}
