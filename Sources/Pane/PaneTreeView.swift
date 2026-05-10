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
    var onSplitRatioChanged: (UUID, Double) -> Void = { _, _ in }

    @ObservedObject private var runtimeRegistry: PaneRuntimeRegistry = .shared
    @EnvironmentObject private var appModel: AppModel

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
            let paneId = pane.id
            let paneKind = pane.kind
            return AnyView(
                PaneLeafChrome(
                    paneId: paneId,
                    paneKind: paneKind,
                    onClose: { [appModel] in appModel.closePaneCascading(paneId: paneId) }
                ) {
                    leafView
                }
                    .focusDim(isFocused: pane.id == focusedPaneId, reduceMotion: reduceMotion)
                    // SwiftUI .contextMenu fires for right-clicks on the
                    // SwiftUI-managed pane chrome (footer / borders). The
                    // terminal NSView intercepts its own right-clicks via
                    // menu(for:) and returns nil while mouse-reporting is
                    // active — so this path is the safety net for vim /
                    // claude / htop sessions.
                    .contextMenu {
                        Button(String(localized: "pane.menu.copy")) {
                            PaneTerminalRegistry.shared.view(for: paneId)?
                                .copySelectionToPasteboard()
                        }
                        Button(String(localized: "pane.menu.paste")) {
                            PaneTerminalRegistry.shared.view(for: paneId)?.paste(nil)
                        }
                        Divider()
                        Button(String(localized: "pane.menu.splitRight")) {
                            NotificationCenter.default.post(name: .nustoSplitRight, object: nil)
                        }
                        Button(String(localized: "pane.menu.splitDown")) {
                            NotificationCenter.default.post(name: .nustoSplitDown, object: nil)
                        }
                        Button(String(localized: "pane.menu.rename")) {
                            NotificationCenter.default.post(
                                name: .nustoRenamePane, object: nil,
                                userInfo: ["paneId": paneId]
                            )
                        }
                        Divider()
                        Button(role: .destructive) {
                            appModel.closePaneCascading(paneId: paneId)
                        } label: {
                            Text(String(localized: "pane.menu.close"))
                        }
                        Button(role: .destructive) {
                            NotificationCenter.default.post(name: .nustoCloseOtherPanes, object: nil)
                        } label: {
                            Text(String(localized: "pane.menu.closeOthers"))
                        }
                        Button(role: .destructive) {
                            NotificationCenter.default.post(name: .nustoCloseAllPanesInWorkspace, object: nil)
                        } label: {
                            Text(String(localized: "pane.menu.closeAll"))
                        }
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

        case .split(let id, let dir, let ratio, let l, let r):
            return AnyView(
                SplitNodeView(
                    splitId: id,
                    direction: dir,
                    modelRatio: ratio,
                    left: l,
                    right: r,
                    renderChild: { renderNode($0) },
                    onCommitRatio: onSplitRatioChanged
                )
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

/// Wraps a leaf pane's content in a hover-aware ZStack that overlays
/// the close pill (Plan 3 §A.5). Hover is tracked at this wrapper so
/// the close pill appears anywhere in the leaf — terminal text, footer,
/// or border — not only when the pointer hits the pill itself. The
/// wrapper is a SwiftUI container that sits above the NSViewRepresentable,
/// so .onHover fires reliably.
///
/// AI terminal panes (`PaneAIRegistry.aiKindByPaneId[paneId] != nil`):
/// the pill overlays the chip slot in PaneFooterBar pixel-perfectly.
/// Browser panes: pill uses the .browser variant for readability against
/// light webpage content. Plain shell terminal panes: handled in Task 6
/// (ShellMiniFooter); for now they get the standard pill anchored 5pt
/// from bottom against the existing terminal background.
private struct PaneLeafChrome<Content: View>: View {
    let paneId: UUID
    let paneKind: Pane.Kind
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content

    @ObservedObject private var aiRegistry: PaneAIRegistry = .shared
    @State private var paneHovered = false

    var body: some View {
        // Plan 3 Tasks 4–6: every pane kind gets a hover-only close pill.
        // AI terminals already have a 24pt footer (PaneFooterBar) — pill
        // overlays the chip slot. Browser panes have a 24pt BrowserFooterBar
        // — pill overlays the OwnerSwatch slot, with .browser variant for
        // readability against light webpages. Plain shell terminals have
        // no permanent footer; we fade in a 22pt ShellMiniFooter on hover
        // so the floating pill has a backdrop.
        let hasAIFooter = paneKind == .terminal && aiRegistry.aiKindByPaneId[paneId] != nil
        let isBrowser = paneKind == .browser
        let isShellTerminal = paneKind == .terminal && !hasAIFooter

        ZStack(alignment: .bottomLeading) {
            content()

            if isShellTerminal {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    ShellMiniFooter(isVisible: paneHovered)
                }
            }

            PaneCloseAffordance(
                isVisible: paneHovered,
                variant: isBrowser ? .browser : .standard,
                onClose: onClose
            )
            .padding(.leading, 10)
            // 5pt above bottom for 24pt AI / browser footers; 4pt for
            // the 22pt shell mini-footer so the pill sits at the same
            // optical position relative to the strip.
            .padding(.bottom, isShellTerminal ? 4 : 5)
        }
        .onHover { paneHovered = $0 }
    }
}
