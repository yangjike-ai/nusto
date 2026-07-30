// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// 16pt hit area with a 14pt link glyph (chain) rendered in the
/// agent's session hue when this terminal owns a browser pane, otherwise
/// in a neutral gray. Bonded = link icon filled with session hue, no halo,
/// no background tint. Unbonded = link icon at muted gray.
/// Hover = small white-tinted background fill.
///
/// Tap = open or focus the bonded browser.
/// Right-click = menu (focus / open new / release).
///
/// Lives at the right edge of `PaneFooterBar` for AI terminals.
/// Hidden on plain shell panes because the entire footer is hidden in
/// that case.
struct BrowserBindingButton: View {
    let paneId: UUID
    let sessionId: UUID

    @EnvironmentObject var appModel: AppModel
    @State private var hovering = false

    var body: some View {
        let bondedId = bondedBrowserId
        let bonded = bondedId != nil

        Image(systemName: bonded ? "link.circle.fill" : "link")
            .font(.system(size: bonded ? 16 : 14, weight: .regular))
            .frame(width: 18, height: 18)
            .foregroundColor(foreground(bonded: bonded))
            .saturation(bonded ? 1.7 : 1.0)
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(hovering ? Color.white.opacity(0.06) : Color.clear)
            )
            .help(bonded
                  ? String(localized: "browser.binding.focus")
                  : String(localized: "browser.binding.open"))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture { primaryTap() }
            .contextMenu { menu(bondedId: bondedId) }
    }

    // MARK: - Tap / menu

    private func primaryTap() {
        appModel.workspaces.openOrFocusBondedBrowser(
            near: paneId,
            sessionId: sessionId
        )
    }

    @ViewBuilder
    private func menu(bondedId: UUID?) -> some View {
        if bondedId != nil {
            Button(String(localized: "browser.binding.focus")) { primaryTap() }
        }
        Button(String(localized: "browser.binding.openNew")) {
            appModel.workspaces.spawnBrowserPane(near: paneId, owner: .free)
        }
        if let id = bondedId {
            Divider()
            Button(String(localized: "browser.binding.release")) {
                appModel.workspaces.updatePaneBrowserOwner(
                    paneId: id,
                    owner: .free
                )
            }
        }
    }

    // MARK: - Bonded resolution

    /// Returns the id of a browser pane in this terminal's workspace
    /// whose owner is `.agent(sessionId)`. Flattens across all tabs of
    /// the workspace — not just the active one — so a browser in a
    /// non-active tab is still detected.
    private var bondedBrowserId: UUID? {
        guard let workspace = appModel.workspaces.workspaces.first(where: { ws in
            ws.tabs.contains(where: { $0.paneTree.allPaneIds.contains(paneId) })
        }) else { return nil }
        for tab in workspace.tabs {
            if let found = tab.paneTree.allPanes.first(where: {
                $0.kind == .browser && $0.browser?.owner == .agent(sessionId)
            }) {
                return found.id
            }
        }
        return nil
    }

    // MARK: - Color

    private func foreground(bonded: Bool) -> Color {
        if bonded {
            return SessionHue.color(for: sessionId)
        }
        let base = Color(white: 0.81)
        return base.opacity(hovering ? 0.9 : 0.55)
    }

}
