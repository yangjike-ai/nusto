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
    @ObservedObject var filters: AtlasFilterState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                projectsSection
                filtersSection
                Spacer(minLength: 12)
                if filters.hasAnyActiveFilter {
                    Button(String(localized: "atlas.sidebar.clearFilters")) { filters.resetAll() }
                        .buttonStyle(.plain)
                        .font(Typography.tag)
                        .foregroundColor(Palette.cyan)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                }
            }
            .padding(.top, 14)
        }
        .frame(width: 220)
        // Transparent so the Atlas backdrop (windowOpacity + CGS blur)
        // shows through. The 1pt right hairline keeps the sidebar
        // visually separated from the graph area.
        .background(Color.clear)
        .overlay(
            Rectangle().fill(Color.white.opacity(0.04)).frame(width: 1),
            alignment: .trailing
        )
    }

    // MARK: - Projects

    private var projectsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionLabel(String(localized: "atlas.sidebar.projects"))
            VStack(spacing: 1) {
                ForEach(projectKeys, id: \.self) { key in
                    projectRow(key)
                }
            }
            .padding(.horizontal, 8)
        }
    }

    private var projectKeys: [String] {
        let withProjects = store.nodes.compactMap { $0.projectCwd }
        var keys = Array(Set(withProjects)).sorted()
        keys.insert("global", at: 0)
        return keys
    }

    private func projectRow(_ key: String) -> some View {
        let displayName = key == "global"
            ? String(localized: "atlas.sidebar.global")
            : (key as NSString).lastPathComponent
        let count = key == "global"
            ? store.nodes.filter { $0.source == .global }.count
            : store.nodes.filter { $0.projectCwd == key }.count
        let active = filters.activeProject == key

        return Button {
            filters.activeProject = (active ? nil : key)
        } label: {
            HStack {
                Text(displayName).foregroundColor(active ? Palette.cyan : Palette.foreground)
                Spacer()
                Text("\(count)").foregroundColor(Palette.subtleText)
            }
            .font(Typography.body)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(active ? Color.white.opacity(0.04) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Filters

    /// Only the Sources section is currently exposed. Edges / Show-only /
    /// Min-hits were hidden because users couldn't tell what those did
    /// and they cluttered the sidebar. The underlying `AtlasFilterState`
    /// fields (`showExplicitEdges`, `showSimilarityEdges`, `orphansOnly`,
    /// `minHits`) keep their default values, which is "show everything",
    /// so removing the UI doesn't change graph behavior.
    private var filtersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel(String(localized: "atlas.sidebar.sources")).padding(.top, 16)
            VStack(spacing: 1) {
                ForEach(MemorySource.allCases, id: \.self) { src in
                    sourceChipRow(src)
                }
            }
            .padding(.horizontal, 8)
        }
    }

    private func sourceChipRow(_ src: MemorySource) -> some View {
        let on = filters.enabledSources.contains(src)
        let count = store.nodes.filter { $0.source == src }.count
        return Button {
            if on { filters.enabledSources.remove(src) }
            else  { filters.enabledSources.insert(src) }
        } label: {
            HStack(spacing: 6) {
                ZStack {
                    Circle().strokeBorder(src.color.opacity(0.6), lineWidth: 1)
                    if on { Circle().fill(src.color).padding(1.5) }
                }
                .frame(width: 8, height: 8)
                Text(src.label)
                    .foregroundColor(on ? Palette.foreground : Palette.subtleText)
                Spacer()
                Text("\(count)")
                    .foregroundColor(Palette.subtleText)
            }
            .font(Typography.body)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func sectionLabel(_ s: String) -> some View {
        Text(s.uppercased())
            .font(Typography.sectionLabel)
            .foregroundColor(Palette.subtleText)
            .tracking(LetterSpacing.sectionLabel)
            .padding(.horizontal, 14)
            .padding(.bottom, 6)
    }
}
