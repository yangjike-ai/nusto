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
    var onCommandClickURL: (UUID, URL) -> Void = { _, _ in }

    @ObservedObject private var runtimeRegistry: PaneRuntimeRegistry = .shared

    var body: some View {
        AnyView(renderNode(root))
    }

    private func renderNode(_ node: PaneNode) -> AnyView {
        switch node {
        case .leaf(let pane):
            let restartToken = runtimeRegistry.restartTokenByPaneId[pane.id] ?? 0
            let leafView: AnyView = {
                switch pane.kind {
                case .terminal:
                    let exitedState = runtimeRegistry.exitedStateByPaneId[pane.id]
                    let searchState = runtimeRegistry.searchStateByPaneId[pane.id]
                    return AnyView(
                        VStack(spacing: 0) {
                            ZStack(alignment: .top) {
                                TerminalPane(
                                    pane: pane,
                                    // Restore the pane's last-known cwd so reopening the app
                                    // drops the user back where they were (defaults to home
                                    // when the path no longer exists or was never persisted).
                                    // pane id flows through as NUSTO_TERMINAL_ID so the
                                    // bundled nusto-mcp client can route back; agentSession-
                                    // Detected piggybacks on the AI registry's current
                                    // classification (sidecar file picks up later changes).
                                    process: .shell(
                                        startingAt: pane.cwd,
                                        paneId: pane.id,
                                        agentSessionDetected: PaneAIRegistry.shared
                                            .aiSessionId(for: pane.id) != nil
                                    ),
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

                                if let searchState, searchState.visible {
                                    let paneId = pane.id
                                    PaneSearchOverlay(
                                        state: searchState,
                                        reduceMotion: reduceMotion,
                                        onQueryChanged: { q in
                                            PaneTreeView.submitSearchQuery(q, paneId: paneId, state: searchState)
                                        },
                                        onNext: { PaneTreeView.sendBinding("navigate_search:next", paneId: paneId) },
                                        onPrev: { PaneTreeView.sendBinding("navigate_search:previous", paneId: paneId) },
                                        onClose: { PaneTreeView.closeSearch(paneId: paneId, state: searchState) },
                                        onToggleCase: { searchState.caseSensitive.toggle() },
                                        onToggleRegex: { searchState.regex.toggle() }
                                    )
                                    .transition(.nustoBar)
                                }

                                let copyActive = runtimeRegistry.copyModeActiveByPaneId[pane.id] ?? false
                                if copyActive {
                                    PaneCopyModeOverlay()
                                        .transition(.opacity)
                                }
                            }
                            .animation(.nustoBar, value: exitedState != nil)
                            .animation(.nustoBar, value: searchState?.visible ?? false)
                            .animation(.nustoBar, value: runtimeRegistry.copyModeActiveByPaneId[pane.id] ?? false)

                            // 1.5px OSC 9;4 progress line. Idle → invisible; running
                            // / error → cyan / red bar at fraction width; indeterminate
                            // → narrow centered segment.
                            PaneProgressLine(
                                state: runtimeRegistry.progressStateByPaneId[pane.id] ?? .idle
                            )

                            // Per-pane status strip: only renders when an AI session
                            // is detected for this pane. Hidden for plain shell panes.
                            PaneFooterBar(paneId: pane.id)
                        }
                    )

                case .browser:
                    return AnyView(
                        VStack(spacing: 0) {
                            BrowserPane(
                                pane: pane,
                                onWebViewReady: { webView in
                                    BrowserRegistry.shared.register(paneId: pane.id, webView: webView)
                                },
                                onCommandClickURL: { url in
                                    onCommandClickURL(pane.id, url)
                                }
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .onTapGesture { onPaneFocus(pane.id) }

                            BrowserFooterBar(pane: pane)
                        }
                    )
                }
            }()
            return AnyView(
                ZStack(alignment: .bottomLeading) {
                    leafView
                        .focusDim(isFocused: pane.id == focusedPaneId, reduceMotion: reduceMotion)
                    // Owner swatch lives OUTSIDE focusDim so the binding signal
                    // stays vivid on unfocused (dimmed) panes. The swatch in
                    // BrowserFooterBar is now a transparent layout spacer; this
                    // overlay is the visible mark.
                    BindingSwatchOverlay(pane: pane)
                }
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

    // MARK: - Search overlay helpers

    @MainActor
    fileprivate static func sendBinding(_ name: String, paneId: UUID) {
        PaneTerminalRegistry.shared.view(for: paneId)?.sendBindingAction(name)
    }

    /// Debounce 80ms before sending a query to ghostty; arm a 100ms
    /// spinner threshold afterward so short queries don't flash a
    /// spinner before SEARCH_TOTAL/SEARCH_SELECTED arrive.
    @MainActor
    fileprivate static func submitSearchQuery(_ q: String, paneId: UUID, state: PaneSearchState) {
        state.loading = false
        let token = q
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            // If the query changed during debounce, skip this submission.
            guard state.query == token else { return }
            sendBinding("search:\(token)", paneId: paneId)
            // Arm spinner if no result has come back after another 100ms.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) {
                if state.query == token, case .idle = state.resultStatus {
                    state.loading = true
                }
            }
        }
    }

    @MainActor
    fileprivate static func closeSearch(paneId: UUID, state: PaneSearchState) {
        state.visible = false
        state.query = ""
        state.resultStatus = .idle
        state.loading = false
        sendBinding("end_search", paneId: paneId)
    }
}
