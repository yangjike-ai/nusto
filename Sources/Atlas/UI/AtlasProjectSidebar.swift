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

struct AtlasProjectSidebar: View {
    @ObservedObject var store: MemoryStore
    @Binding var activeProject: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionLabel("PROJECTS")
            VStack(spacing: 1) {
                ForEach(projectKeys, id: \.self) { key in
                    projectRow(key)
                }
            }
            .padding(.horizontal, 8)

            sectionLabel("FILTERS").padding(.top, 14)
            VStack(spacing: 1) {
                Toggle("Show similarity edges", isOn: $store.showSimilarityEdges)
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
                    .toggleStyle(.checkbox)
                    .padding(.horizontal, 12)
            }

            Spacer()
        }
        .frame(width: 200)
        .padding(.top, 14)
        .background(Palette.background)
    }

    private var projectKeys: [String] {
        let withProjects = store.nodes.compactMap { $0.projectCwd }
        var keys = Array(Set(withProjects)).sorted()
        keys.insert("global", at: 0)
        return keys
    }

    private func sectionLabel(_ s: String) -> some View {
        Text(s)
            .font(Typography.sectionLabel)
            .foregroundColor(Palette.subtleText)
            .tracking(LetterSpacing.sectionLabel)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
    }

    private func projectRow(_ key: String) -> some View {
        let displayName = key == "global" ? "~ global" : (key as NSString).lastPathComponent
        let count = key == "global"
            ? store.nodes.filter { $0.source == .global }.count
            : store.nodes.filter { $0.projectCwd == key }.count
        let active = activeProject == key

        return Button {
            activeProject = (active ? nil : key)
        } label: {
            HStack {
                Text(displayName).foregroundColor(active ? Palette.cyan : Palette.foreground)
                Spacer()
                Text("\(count)").foregroundColor(Palette.subtleText)
            }
            .font(Typography.body)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(active ? Color.white.opacity(0.04) : Color.clear)
        }
        .buttonStyle(.plain)
    }
}
