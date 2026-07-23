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

/// 7-pane settings shell with a sidebar + top search bar (Q-D).
/// Search filters which rows light up across panes; clicking a result
/// jumps to the right pane and surfaces that row.
struct SettingsRoot: View {
    @State private var selectedPane: SettingsPane = .general
    @State private var searchQuery: String = ""
    @State private var hitToScroll: SettingsRow.ID?

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            HStack(spacing: 0) {
                sidebar
                Divider()
                detail
            }
        }
        .frame(width: 960, height: 680)
        // Opaque Palette.surface — matches the main window's workspace
        // background. The earlier .hudWindow magshing pulled blurred
        // desktop pixels through ~58% of the chrome, which made the
        // settings sheet illegible over light wallpapers. The 0.5pt
        // top-edge highlight is kept; reads as a hairline lit edge on
        // native macOS panels.
        .background(
            Palette.surface
                .overlay(alignment: .top) {
                    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.5)
                }
        )
        // Deep links (e.g. titlebar quota bar → quota pane): the pending
        // pane covers a cold Settings scene (onAppear), the notification
        // covers an already-open one (onReceive).
        .onAppear {
            if let pending = SettingsDeepLink.pendingPane {
                selectedPane = pending
                SettingsDeepLink.pendingPane = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nustoOpenSettingsPane)) { note in
            if let pane = note.object as? SettingsPane {
                selectedPane = pane
            }
        }
    }

    // MARK: - Search bar

    private var searchBar: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(Palette.subtleText)
                TextField(String(localized: "settings.search.placeholder"), text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(Typography.body)
                if !searchQuery.isEmpty {
                    Button { searchQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(Palette.subtleText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.black.opacity(0.30))
                    .overlay(RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5))
            )
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .overlay(
            Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1),
            alignment: .bottom
        )
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(SettingsPane.allCases) { pane in
                    sidebarRow(pane)
                }
                if !searchQuery.isEmpty {
                    Divider().padding(.vertical, 8)
                    Text(String(localized: "settings.matches"))
                        .font(Typography.tag)
                        .foregroundColor(Palette.subtleText)
                        .tracking(LetterSpacing.sectionLabel)
                        .padding(.horizontal, 10).padding(.bottom, 4)
                    if searchHits.isEmpty {
                        Text(String(localized: "settings.noMatch"))
                            .font(Typography.tag)
                            .foregroundColor(Palette.subtleText)
                            .padding(.horizontal, 10)
                    }
                    ForEach(searchHits) { hit in
                        Button {
                            selectedPane = hit.pane
                            hitToScroll = hit.id
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(hit.label)
                                    .foregroundColor(Palette.foreground)
                                    .font(Typography.body)
                                Text(hit.pane.title)
                                    .font(Typography.tag)
                                    .foregroundColor(Palette.subtleText)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .frame(width: 232)
        .background(Color.black.opacity(0.10))
    }

    private func sidebarRow(_ pane: SettingsPane) -> some View {
        Button {
            selectedPane = pane
            hitToScroll = nil
        } label: {
            HStack(spacing: 8) {
                Image(systemName: pane.icon)
                    .font(.system(size: 12))
                    .foregroundColor(selectedPane == pane ? Palette.cyan : Palette.subtleText)
                    .frame(width: 18)
                Text(pane.title)
                    .foregroundColor(selectedPane == pane ? Palette.foreground : Palette.subtleText)
                    .font(Typography.body)
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(selectedPane == pane ? Color.white.opacity(0.04) : Color.clear)
            )
            .overlay(alignment: .leading) {
                if selectedPane == pane {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Palette.cyan)
                        .frame(width: 2, height: 14)
                        .padding(.leading, -6)
                }
            }
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        Group {
            switch selectedPane {
            case .general:    GeneralPane()
            case .appearance: AppearancePane()
            case .terminal:   TerminalSettingsPane()
            case .shortcuts:  ShortcutsSettingsPane()
            case .atlas:      AtlasSettingsPane()
            case .browser:
                if FeatureFlags.browserPane { BrowserSettingsPane() }
            case .quota:      QuotaSettingsPane()
            case .remote:     RemoteSettingsPane()
            case .about:      AboutPane()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Search

    private var searchHits: [SettingsRow] {
        let q = searchQuery.lowercased()
        guard !q.isEmpty else { return [] }
        return SettingsCatalog.rows.filter {
            $0.label.lowercased().contains(q)
                || $0.keywords.contains(where: { $0.contains(q) })
                || $0.pane.title.lowercased().contains(q)
        }
    }
}

// MARK: - Pane registry

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, appearance, terminal, shortcuts, atlas, browser, quota, remote, about

    var id: String { rawValue }

    /// Manual `allCases` so the Browser tab can be hidden while its
    /// feature flag is off; the `.browser` case itself stays for the
    /// title/icon/detail switches below.
    static var allCases: [SettingsPane] {
        FeatureFlags.browserPane
            ? [.general, .appearance, .terminal, .shortcuts, .atlas, .browser, .quota, .remote, .about]
            : [.general, .appearance, .terminal, .shortcuts, .atlas, .quota, .remote, .about]
    }

    var title: String {
        switch self {
        case .general:    String(localized: "settings.general.title")
        case .appearance: String(localized: "settings.appearance.title")
        case .terminal:   String(localized: "settings.terminal.title")
        case .shortcuts:  String(localized: "settings.shortcuts.title")
        case .atlas:      String(localized: "settings.atlas.title")
        case .browser:    String(localized: "settings.browser.title")
        case .quota:      String(localized: "settings.quota.title")
        case .remote:     String(localized: "settings.remote.title")
        case .about:      String(localized: "settings.about.title")
        }
    }

    var icon: String {
        switch self {
        case .general:    "gear"
        case .appearance: "paintbrush"
        case .terminal:   "terminal"
        case .shortcuts:  "keyboard"
        case .atlas:      "circle.hexagongrid"
        case .browser:    "safari"
        case .quota:      "chart.bar.xaxis"
        case .remote:     "antenna.radiowaves.left.and.right"
        case .about:      "info.circle"
        }
    }
}

/// One indexable settings row, used by the top search bar to surface
/// settings across panes. Pane views render however they like —
/// missing entries here just don't appear in search results.
struct SettingsRow: Identifiable, Equatable {
    let id: String
    let label: String
    let keywords: [String]
    let pane: SettingsPane
}

enum SettingsCatalog {
    static let rows: [SettingsRow] = [
        .init(id: "general.language",
              label: String(localized: "settings.catalog.general.language"),
              keywords: ["language", "locale", "english", "chinese", "zh", "中文", "语言"],
              pane: .general),
        .init(id: "appearance.opacity",
              label: String(localized: "settings.catalog.appearance.opacity"),
              keywords: ["transparency", "alpha"],
              pane: .appearance),
        .init(id: "appearance.blur",
              label: String(localized: "settings.catalog.appearance.blur"),
              keywords: ["vibrancy"],
              pane: .appearance),
        .init(id: "appearance.reduceMotion",
              label: String(localized: "settings.catalog.appearance.reduceMotion"),
              keywords: ["animation", "accessibility"],
              pane: .appearance),
        .init(id: "terminal.config",
              label: String(localized: "settings.catalog.terminal.config"),
              keywords: ["ghostty", "font", "shell", "color", "json"],
              pane: .terminal),
        .init(id: "shortcuts.keys",
              label: String(localized: "settings.catalog.shortcuts.keys"),
              keywords: ["keybindings", "hotkey", "command", "json"],
              pane: .shortcuts),
        .init(id: "atlas.sources",
              label: String(localized: "settings.catalog.atlas.sources"),
              keywords: ["claude", "codex", "agents", "gemini", "cursor", "aider", "obsidian", "scope"],
              pane: .atlas),
        .init(id: "atlas.customPaths",
              label: String(localized: "settings.catalog.atlas.customPaths"),
              keywords: ["path", "directory", "folder", "obsidian", "vault"],
              pane: .atlas),
        .init(id: "browser.mcp",
              label: String(localized: "settings.catalog.browser.mcp"),
              keywords: ["browser", "mcp", "claude", "codex", "agent", "snippet", "json"],
              pane: .browser),
        .init(id: "quota.install",
              label: String(localized: "settings.catalog.quota.install"),
              keywords: ["claude", "statusline"],
              pane: .quota),
        .init(id: "quota.providers",
              label: String(localized: "settings.catalog.quota.providers"),
              keywords: ["claude", "codex", "kimi", "titlebar", "quota", "额度"],
              pane: .quota),
        .init(id: "remote.pairing",
              label: String(localized: "settings.catalog.remote.pairing"),
              keywords: ["phone", "qr", "pair", "url", "register"],
              pane: .remote),
        .init(id: "remote.keepAlive",
              label: String(localized: "settings.catalog.remote.keepAlive"),
              keywords: ["reconnect", "auto", "保活", "重连"],
              pane: .remote),
        .init(id: "about.version",
              label: String(localized: "settings.catalog.about.version"),
              keywords: ["agpl", "license", "build"],
              pane: .about),
    ]
    // Hidden together with the Browser settings tab while the feature
    // flag is off.
    .filter { FeatureFlags.browserPane || $0.pane != .browser }
}

/// Deep-link target for "open Settings at pane X" entry points (e.g. the
/// titlebar quota bar). The entry point sets `pendingPane` AND posts
/// `.nustoOpenSettingsPane`: the pending value covers a cold Settings
/// scene (consumed in `SettingsRoot.onAppear`), the notification covers
/// an already-open one.
enum SettingsDeepLink {
    /// Set on tap (main), consumed in onAppear/onReceive (main) — the
    /// deep-link is a main-actor handoff in practice.
    nonisolated(unsafe) static var pendingPane: SettingsPane?
}
