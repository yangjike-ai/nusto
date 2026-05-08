// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// 16pt hit area with a 14pt globe glyph rendered in the agent's
/// session hue when this terminal owns a browser pane, otherwise in a
/// neutral gray. Tap = open or focus the bonded browser. Right-click =
/// menu (focus / open new / release).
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

        Image(systemName: "globe")
            .font(.system(size: 12, weight: .regular))
            .frame(width: 16, height: 16)
            .foregroundColor(foreground(bonded: bondedId != nil))
            .shadow(
                color: bondedId != nil
                    ? SessionHue.color(for: sessionId).opacity(0.55)
                    : .clear,
                radius: 3
            )
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(hovering ? Color.white.opacity(0.06) : Color.clear)
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture { primaryTap() }
            .help(bondedId != nil ? "Focus bonded browser" : "Open browser pane")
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
        var found: UUID?
        Self.walkLeaves(in: workspace.paneTree.root) { pane in
            if pane.kind == .browser,
               case .agent(let sid) = pane.browser?.owner,
               sid == sessionId {
                found = pane.id
            }
        }
        return found
    }

    private static func walkLeaves(in node: PaneNode, _ visit: (Pane) -> Void) {
        switch node {
        case .leaf(let p):
            visit(p)
        case .split(_, _, let l, let r):
            walkLeaves(in: l, visit)
            walkLeaves(in: r, visit)
        }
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
