// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// 16pt hit area with a 14pt Safari-style compass glyph rendered in the
/// agent's session hue when this terminal owns a browser pane, otherwise
/// in a neutral gray. Tap = open or focus the bonded browser.
/// Right-click = menu (focus / open new / release).
///
/// Uses `safari` (compass) rather than `globe` so it reads as distinct
/// from the URL row's globe icon next door in the browser pane.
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

        Image(systemName: "safari")
            .font(.system(size: 14, weight: .regular))
            .frame(width: 16, height: 16)
            .foregroundColor(foreground(bonded: bonded))
            .shadow(
                color: bonded
                    ? SessionHue.color(for: sessionId).opacity(0.85)
                    : .clear,
                radius: 4
            )
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(backgroundFill(bonded: bonded))
            )
            .help(bonded ? "Focus bonded browser" : "Open browser pane")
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
            Button("Focus bonded browser") { primaryTap() }
        }
        Button("Open new browser pane") {
            appModel.workspaces.spawnBrowserPane(near: paneId, owner: .free)
        }
        if let id = bondedId {
            Divider()
            Button("Release binding") {
                appModel.workspaces.updatePaneBrowserOwner(
                    paneId: id,
                    owner: .free
                )
            }
        }
    }

    // MARK: - Bonded resolution

    /// Returns the id of a browser pane in this terminal's workspace
    /// whose owner is `.agent(sessionId)`. Walks the active workspace's
    /// pane tree on every render via a read-only recursive descent —
    /// no mutation of any @Published state.
    private var bondedBrowserId: UUID? {
        guard let workspace = appModel.workspaces.workspaces.first(where: { ws in
            ws.paneTree.allPaneIds.contains(paneId)
        }) else { return nil }
        return workspace.paneTree.allPanes.first(where: {
            $0.kind == .browser && $0.browser?.owner == .agent(sessionId)
        })?.id
    }

    // MARK: - Color

    private func foreground(bonded: Bool) -> Color {
        if bonded {
            return SessionHue.color(for: sessionId)
        }
        let base = Color(white: 0.81)
        return base.opacity(hovering ? 0.9 : 0.55)
    }

    /// Background tint: when bonded, a subtle session-hue wash makes
    /// the button readable even when the hue itself is close to gray
    /// (fog / sand). When unbonded, only show a hover affordance.
    private func backgroundFill(bonded: Bool) -> Color {
        if bonded {
            let base = SessionHue.color(for: sessionId)
            return base.opacity(hovering ? 0.30 : 0.18)
        }
        return hovering ? Color.white.opacity(0.06) : Color.clear
    }
}
