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

import AppKit
import SwiftUI

/// 7-pane settings shell with a sidebar + top search bar (Q-D).
/// Search filters which rows light up across panes; clicking a result
/// jumps to the right pane and surfaces that row.
struct SettingsRoot: View {
    @EnvironmentObject private var appModel: AppModel
    @State private var selectedPane: SettingsPane = .general
    @State private var searchQuery: String = ""
    @State private var hitToScroll: SettingsRow.ID?

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 1)
            detail
        }
        .frame(
            minWidth: 820,
            idealWidth: 960,
            maxWidth: .infinity,
            minHeight: 600,
            idealHeight: 680,
            maxHeight: .infinity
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
        .background(SettingsGlassWindowBackground().ignoresSafeArea())
        .background(SettingsWindowMaterialConfigurator())
        // The window is non-opaque with a clear background (set by the
        // configurator above), so AppKit does not clip the content to the
        // window's rounded corners for us — the frosted background would
        // paint square corners. Mask (not clipShape): the mask extends into
        // the titlebar, so the backdrop keeps covering the traffic-light
        // row while all four corners get rounded. clipShape would clip the
        // backdrop to the safe area and leave the titlebar transparent.
        .mask(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .ignoresSafeArea()
        )
        .preferredColorScheme(.dark)
    }

    // MARK: - Search bar

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(SettingsGlass.secondaryText)
            TextField(String(localized: "settings.search.placeholder"), text: $searchQuery)
                .textFieldStyle(.plain)
                .font(Typography.body)
            if !searchQuery.isEmpty {
                Button { searchQuery = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(SettingsGlass.secondaryText)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 36)
        .settingsGlassSurface(cornerRadius: 11, tint: SettingsGlass.searchTint)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 12) {
            searchBar
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(SettingsPane.allCases) { pane in
                        sidebarRow(pane)
                    }
                    if !searchQuery.isEmpty {
                        Rectangle()
                            .fill(Color.white.opacity(0.07))
                            .frame(height: 1)
                            .padding(.vertical, 8)
                        Text(String(localized: "settings.matches"))
                            .font(Typography.tag)
                            .foregroundColor(SettingsGlass.secondaryText)
                            .tracking(LetterSpacing.sectionLabel)
                            .padding(.horizontal, 10).padding(.bottom, 4)
                        if searchHits.isEmpty {
                            Text(String(localized: "settings.noMatch"))
                                .font(Typography.tag)
                                .foregroundColor(SettingsGlass.secondaryText)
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
                                        .foregroundColor(SettingsGlass.secondaryText)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(14)
        .frame(width: 232)
        .background(SettingsGlassSidebarBackground())
    }

    private func sidebarRow(_ pane: SettingsPane) -> some View {
        Button {
            selectedPane = pane
            hitToScroll = nil
        } label: {
            HStack(spacing: 8) {
                Image(systemName: pane.icon)
                    .font(.system(size: 12))
                    .foregroundColor(selectedPane == pane ? Palette.cyan : SettingsGlass.secondaryText)
                    .frame(width: 18)
                Text(pane.title)
                    .foregroundColor(selectedPane == pane ? Palette.foreground : SettingsGlass.secondaryText)
                    .font(Typography.body)
                Spacer()
                if pane == .remote,
                   !appModel.remote.snapshot.pendingPairingRequests.isEmpty {
                    Text("\(appModel.remote.snapshot.pendingPairingRequests.count)")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(SettingsGlass.badgeForeground)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(Palette.warning, in: Capsule())
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(selectedPane == pane ? SettingsGlass.selectionTint : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(
                                selectedPane == pane ? Palette.cyan.opacity(0.20) : Color.clear,
                                lineWidth: 1
                            )
                    )
            )
            .overlay(alignment: .leading) {
                if selectedPane == pane {
                    Capsule()
                        .fill(Palette.cyan)
                        .frame(width: 3, height: 19)
                        .padding(.leading, -6)
                        .shadow(color: Palette.cyan.opacity(0.65), radius: 7)
                }
            }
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
            case .remote:     RemoteSettingsPane(openAbout: { selectedPane = .about })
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

/// The Settings scene otherwise supplies an opaque window backing color,
/// which hides the desktop material before SwiftUI's glass can sample it.
private struct SettingsWindowMaterialConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        SettingsWindowMaterialView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? SettingsWindowMaterialView)?.applyWindowMaterial()
    }
}

private final class SettingsWindowMaterialView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyWindowMaterial()
    }

    func applyWindowMaterial() {
        window?.isOpaque = false
        window?.backgroundColor = .clear
        window?.titlebarAppearsTransparent = true
        window?.styleMask.insert(.fullSizeContentView)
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
        var panes: [SettingsPane] = [
            .general, .appearance, .terminal, .shortcuts,
            .atlas, .browser, .quota, .remote, .about
        ]
        if !FeatureFlags.atlasSettingsPane {
            panes.removeAll { $0 == .atlas }
        }
        if !FeatureFlags.browserPane {
            panes.removeAll { $0 == .browser }
        }
        return panes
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
        .init(id: "terminal.footerBar",
              label: String(localized: "settings.catalog.terminal.footerBar"),
              keywords: ["footer", "status", "bar", "pane", "bottom", "底部", "状态栏"],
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
              keywords: ["browser", "mcp", "claude", "codex", "grok", "agent", "snippet", "json"],
              pane: .browser),
        .init(id: "quota.install",
              label: String(localized: "settings.catalog.quota.install"),
              keywords: ["claude", "statusline"],
              pane: .quota),
        .init(id: "quota.providers",
              label: String(localized: "settings.catalog.quota.providers"),
              keywords: ["claude", "codex", "kimi", "grok", "grok build", "titlebar", "sidebar", "侧边栏", "quota", "额度"],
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
        .init(id: "about.betaUpdates",
              label: String(localized: "settings.catalog.about.betaUpdates"),
              keywords: ["beta", "update", "channel", "prerelease", "灰度", "更新"],
              pane: .about),
    ]
    // Search cannot become a back door into a hidden settings pane.
    .filter {
        (FeatureFlags.atlasSettingsPane || $0.pane != .atlas)
            && (FeatureFlags.browserPane || $0.pane != .browser)
    }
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
