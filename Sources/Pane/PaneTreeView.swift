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

struct PaneTreeView: View {
    let root: PaneNode
    let focusedPaneId: UUID?
    let reduceMotion: Bool
    let onPaneFocus: (UUID) -> Void
    var onTerminalReady: (Pane, GhosttyTerminalView) -> Void = { _, _ in }
    var onRestart: (UUID) -> Void = { _ in }
    var onClose: (UUID) -> Void = { _ in }

    @ObservedObject private var runtimeRegistry: PaneRuntimeRegistry = .shared

    var body: some View {
        AnyView(renderNode(root))
    }

    private func renderNode(_ node: PaneNode) -> AnyView {
        switch node {
        case .leaf(let pane):
            let exitedState = runtimeRegistry.exitedStateByPaneId[pane.id]
            let restartToken = runtimeRegistry.restartTokenByPaneId[pane.id] ?? 0
            return AnyView(
                VStack(spacing: 0) {
                    ZStack(alignment: .top) {
                        TerminalPane(
                            pane: pane,
                            process: .defaultShell,
                            // Click on the terminal area itself also moves focus —
                            // the SwiftUI .onTapGesture wrapping the whole leaf
                            // didn't fire because GhosttyTerminalView consumes
                            // mouseDown before SwiftUI gets a chance.
                            onClick: { onPaneFocus(pane.id) },
                            onTerminalReady: { _, view in onTerminalReady(pane, view) }
                        )
                        .opacity(exitedState != nil ? 0.55 : 1.0)

                        if let exitedState {
                            PaneExitedBar(
                                state: exitedState,
                                onRestart: { onRestart(pane.id) },
                                onClose: { onClose(pane.id) }
                            )
                            .transition(.nustoBar)
                        }
                    }
                    .animation(.nustoBar, value: exitedState != nil)

                    // Per-pane status strip: only renders when an AI session
                    // is detected for this pane. Hidden for plain shell panes.
                    PaneFooterBar(paneId: pane.id)
                }
                .focusDim(isFocused: pane.id == focusedPaneId, reduceMotion: reduceMotion)
                // Stable identity by pane id so SwiftUI prefers update over
                // recreate when the surrounding tree restructures (split,
                // close-sibling). Without this, ⌘D wraps the leaf in a new
                // HStack and SwiftUI tears down the inner TerminalPane —
                // the registry rebuilds the view from cache, but a clean
                // identity makes the recreation unnecessary in the first
                // place and keeps focus / first-responder state intact.
                //
                // The restart token suffix bumps identity on restart so
                // SwiftUI tears down the representable and makeNSView
                // spawns a fresh surface. When restartToken == 0, identity
                // matches the old "\(pane.id)" form.
                .id("\(pane.id)-\(restartToken)")
            )

        case .split(.vertical, _, let l, let r):
            return AnyView(
                HStack(spacing: 1) {
                    renderNode(l)
                        .frame(maxWidth: .infinity)
                    Color.gray.opacity(0.04).frame(width: 1)
                    renderNode(r)
                        .frame(maxWidth: .infinity)
                }
            )

        case .split(.horizontal, _, let top, let bottom):
            return AnyView(
                VStack(spacing: 1) {
                    renderNode(top)
                        .frame(maxHeight: .infinity)
                    Color.gray.opacity(0.04).frame(height: 1)
                    renderNode(bottom)
                        .frame(maxHeight: .infinity)
                }
            )
        }
    }

}
