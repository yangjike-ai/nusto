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

/// Left sidebar of the atlas: project filter (single-select) and source
/// filter (multi-select with explicit "全部" row mutually exclusive of
/// any specific selection). The "全部" row sits at the top of each
/// section as a dedicated level-0 affordance — visually heavier weight
/// and a hairline separator below it — so the rest-state of "no filter"
/// is always one click away.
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

    // MARK: - Projects (single-select)

    private var projectsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionLabel(String(localized: "atlas.sidebar.projects"))
            VStack(spacing: 1) {
                allProjectsRow
                sectionDivider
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

    private var allProjectsRow: some View {
        let active = filters.activeProject == nil
        return allRow(
            active: active,
            count: store.nodes.count
        ) {
            filters.activeProject = nil
        }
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
            HStack(spacing: 8) {
                indentIndicator(active: active)
                Text(displayName).foregroundColor(active ? Palette.foreground : Palette.subtleText)
                Spacer()
                Text("\(count)").foregroundColor(Palette.subtleText)
            }
            .font(Typography.body)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(active ? Color.white.opacity(0.04) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Sources (multi-select w/ "全部" exclusion)

    /// Only the Sources section is currently exposed. Edges / Show-only /
    /// Min-hits were hidden because users couldn't tell what those did
    /// and they cluttered the sidebar. The underlying `AtlasFilterState`
    /// fields (`showExplicitEdges`, `showSimilarityEdges`, `orphansOnly`,
    /// `minHits`) keep their default values, which is "show everything",
    /// so removing the UI doesn't change graph behavior.
    private var filtersSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionLabel(String(localized: "atlas.sidebar.sources")).padding(.top, 16)
            VStack(spacing: 1) {
                allSourcesRow
                sectionDivider
                ForEach(MemorySource.allCases, id: \.self) { src in
                    sourceChipRow(src)
                }
            }
            .padding(.horizontal, 8)
        }
    }

    private var allSourcesRow: some View {
        let active = filters.isAllSourcesActive
        return allRow(
            active: active,
            count: store.nodes.count
        ) {
            filters.selectAllSources()
        }
    }

    private func sourceChipRow(_ src: MemorySource) -> some View {
        let on = !filters.isAllSourcesActive && filters.enabledSources.contains(src)
        let count = store.nodes.filter { $0.source == src }.count
        return Button {
            filters.toggleSource(src)
        } label: {
            HStack(spacing: 8) {
                indentIndicator(active: on)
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
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(on ? Color.white.opacity(0.04) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Shared row + section pieces

    /// "全部" row used by both Projects and Sources sections. Visually
    /// heavier than the item rows underneath (semibold + cyan accent
    /// when active) so the rest-state is unmistakable, and a hairline
    /// below it makes the level-0 vs level-1 split obvious.
    private func allRow(active: Bool, count: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Rectangle()
                    .fill(active ? Palette.cyan : Color.clear)
                    .frame(width: 2, height: 12)
                Text(String(localized: "atlas.sidebar.all"))
                    .font(Typography.body.weight(.semibold))
                    .foregroundColor(active ? Palette.cyan : Palette.subtleText)
                Spacer()
                Text("\(count)")
                    .foregroundColor(Palette.subtleText)
                    .font(Typography.body)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(active ? Palette.cyan.opacity(0.08) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }

    /// Vertical bar at the start of each item row — invisible when the
    /// row is idle, cyan when the row is the active selection. Doubles
    /// as the consistent leading indent that makes child rows read as
    /// "subordinate to" the All row above.
    private func indentIndicator(active: Bool) -> some View {
        Rectangle()
            .fill(active ? Palette.cyan : Color.clear)
            .frame(width: 2, height: 12)
    }

    /// 1pt hairline between the All row and the specific items below.
    /// Sells the hierarchy without resorting to indentation.
    private var sectionDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.05))
            .frame(height: 1)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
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
