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
import os

extension Notification.Name {
    static let nustoWorkspaceClosed = Notification.Name("nustoWorkspaceClosed")
    static let nustoToggleSidebarPin = Notification.Name("nustoToggleSidebarPin")
    static let nustoOpenAtlasFullMode = Notification.Name("nustoOpenAtlasFullMode")
    /// Open the Settings window at a specific pane (object: SettingsPane).
    /// Posted by deep-link entry points like the titlebar quota bar.
    static let nustoOpenSettingsPane = Notification.Name("nustoOpenSettingsPane")
    /// Routed through SwiftUI's `openSettings` environment action on macOS 14+.
    static let nustoRequestOpenSettings = Notification.Name("nustoRequestOpenSettings")
    static let nustoOpenMemoryPicker = Notification.Name("nustoOpenMemoryPicker")
    static let nustoTogglePalette = Notification.Name("nustoTogglePalette")
    static let nustoSaveSelectionAsMemory = Notification.Name("nustoSaveSelectionAsMemory")
    // Right-click pane menu split actions. Posted by GhosttyTerminalView after
    // the right-clicked pane has been made first responder, so focusedPaneId is
    // already correct when the handler fires.
    static let nustoSplitRight = Notification.Name("nustoSplitRight")
    static let nustoSplitLeft  = Notification.Name("nustoSplitLeft")
    static let nustoSplitDown  = Notification.Name("nustoSplitDown")
    static let nustoSplitUp    = Notification.Name("nustoSplitUp")
    // Close-related siblings. Posted by Plan 2's menu bar and Plan 3's
    // chrome context menu; AppModel routes them to closePaneCascading
    // on the focused workspace.
    static let nustoClosePane = Notification.Name("nustoClosePane")
    static let nustoCloseOtherPanes = Notification.Name("nustoCloseOtherPanes")
    static let nustoCloseAllPanesInWorkspace = Notification.Name("nustoCloseAllPanesInWorkspace")
    /// Posted by the chrome context menu / sidebar pane row right-click
    /// when the user picks "Rename Pane…". userInfo carries `paneId: UUID`.
    /// No handler in v1 — rename UI is a follow-up. Plan 3 routes the
    /// notification so the menu item is wired now.
    static let nustoRenamePane = Notification.Name("nustoRenamePane")
    /// Plan 3 Task 9: ⌘Z restore the most recently closed pane (or the
    /// most recent batch). Observed by AppModel.
    static let nustoUndoClosePane = Notification.Name("nustoUndoClosePane")
    // File-menu spawn actions. Window-level handler lives in AppDelegate
    // (it owns spawnWindow); the pane-level handler lives in AppModel
    // (splitFocusedRight on the active workspace).
    static let nustoNewWindow = Notification.Name("nustoNewWindow")
    static let nustoNewPane = Notification.Name("nustoNewPane")
}

@MainActor
enum SettingsWindowRequest {
    static func open() {
        NSApp.activate(ignoringOtherApps: true)
        if #available(macOS 14.0, *) {
            NotificationCenter.default.post(name: .nustoRequestOpenSettings, object: nil)
        } else {
            NSApp.sendAction(
                NSSelectorFromString("showSettingsWindow:"),
                to: nil,
                from: nil
            )
        }
    }
}

@MainActor
final class ShortcutHandler {
    let appModel: AppModel
    weak var windowController: MainWindowController?

    private static let log = Logger(subsystem: "app.nusto", category: "shortcuts")

    init(appModel: AppModel) {
        self.appModel = appModel
        installSplitNotificationHandlers()
    }

    private func installSplitNotificationHandlers() {
        let nc = NotificationCenter.default
        // queue: .main guarantees the block runs on the main thread, so the
        // body is in fact main-actor isolated even though the closure type is
        // @Sendable. assumeIsolated lets us touch main-actor state without
        // hopping through Task, which would defer the split by a tick.
        nc.addObserver(forName: .nustoSplitRight, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let id = self.appModel.workspaces.activeId else { return }
                self.appModel.workspaces.splitFocusedRight(in: id)
            }
        }
        nc.addObserver(forName: .nustoSplitLeft, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let id = self.appModel.workspaces.activeId else { return }
                self.appModel.workspaces.splitFocusedLeft(in: id)
            }
        }
        nc.addObserver(forName: .nustoSplitDown, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let id = self.appModel.workspaces.activeId else { return }
                self.appModel.workspaces.splitFocusedDown(in: id)
            }
        }
        nc.addObserver(forName: .nustoSplitUp, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let id = self.appModel.workspaces.activeId else { return }
                self.appModel.workspaces.splitFocusedUp(in: id)
            }
        }
    }

    func handle(_ action: ShortcutAction) {
        switch action {
        case .newWorkspace:
            appModel.workspaces.create(name: "Workspace \(appModel.workspaces.workspaces.count + 1)")

        case .newPaneInWorkspace:
            // For Plan 1, treat as splitRight on focused pane.
            handle(.splitRight)

        case .newBrowserPane:
            guard let wsId = appModel.workspaces.activeId,
                  let ws = appModel.workspaces.workspaces.first(where: { $0.id == wsId }),
                  let focused = ws.activeTab?.paneTree.focusedPaneId else { return }
            appModel.workspaces.spawnBrowserPane(near: focused)

        case .splitRight:
            guard let id = appModel.workspaces.activeId else { return }
            appModel.workspaces.splitFocusedRight(in: id)

        case .splitDown:
            guard let id = appModel.workspaces.activeId else { return }
            appModel.workspaces.splitFocusedDown(in: id)

        case .closePane:
            guard let activeId = appModel.workspaces.activeId,
                  let ws = appModel.workspaces.workspaces.first(where: { $0.id == activeId }),
                  let focused = ws.activeTab?.paneTree.focusedPaneId
            else { return }
            // Route through the cascading close so an agent terminal also
            // takes its bonded browser down with it (Task 19).
            appModel.closePaneCascading(paneId: focused)

        case .closeWorkspace:
            if let id = appModel.workspaces.activeId {
                // Funnel through the same AI-session confirmation flow
                // the context-menu Close uses — losing a live claude/codex
                // session to a misfired ⌘⇧W is worth one tap of friction.
                appModel.requestCloseWorkspace(id: id)
            }

        case .switchWorkspace(let idx):
            let list = appModel.workspaces.workspaces
            guard idx < list.count else { return }
            appModel.workspaces.activate(id: list[idx].id)

        case .switchTab(let idx):
            appModel.workspaces.activateTab(atIndex: idx)

        case .nextTab:
            appModel.workspaces.cycleToNextTab()

        case .prevTab:
            appModel.workspaces.cycleToPrevTab()

        case .nextWorkspace:
            appModel.workspaces.cycleToNextWorkspace()

        case .prevWorkspace:
            appModel.workspaces.cycleToPrevWorkspace()

        case .toggleSidebarPin:
            NotificationCenter.default.post(name: .nustoToggleSidebarPin, object: nil)

        case .toggleAtlasFullMode:
            NotificationCenter.default.post(name: .nustoOpenAtlasFullMode, object: nil)

        case .openPalette:
            NotificationCenter.default.post(name: .nustoTogglePalette, object: nil)

        case .clearScrollback:
            // Plan 1: no-op. Wired by a later plan.
            break

        case .openSettings:
            SettingsWindowRequest.open()

        case .newWindow:
            if let appDelegate = NSApp.delegate as? AppDelegate {
                appDelegate.spawnWindow()
            }

        case .insertMemoryAtCursor:
            NotificationCenter.default.post(name: .nustoOpenMemoryPicker, object: nil)

        case .openFindBar:
            guard let activeId = appModel.workspaces.activeId,
                  let ws = appModel.workspaces.workspaces.first(where: { $0.id == activeId }),
                  let paneId = ws.activeTab?.paneTree.focusedPaneId else { return }
            let state = PaneRuntimeRegistry.shared.searchState(for: paneId)
            let view = PaneTerminalRegistry.shared.view(for: paneId)
            if state.visible {
                // Toggle off — same as clicking the X button.
                state.visible = false
                state.query = ""
                state.resultStatus = .idle
                state.loading = false
                view?.sendBindingAction("end_search")
            } else {
                state.visible = true
                state.query = ""
                state.resultStatus = .idle
                state.loading = false
                view?.sendBindingAction("start_search")
            }

        case .toggleCopyMode:
            guard let activeId = appModel.workspaces.activeId,
                  let ws = appModel.workspaces.workspaces.first(where: { $0.id == activeId }),
                  let paneId = ws.activeTab?.paneTree.focusedPaneId else { return }
            PaneTerminalRegistry.shared.view(for: paneId)?
                .sendBindingAction("activate_key_table:copy")

        case .showBrowserDevToolsHint:
            // No UI surface in v1: programmatic WKWebView Inspector toggle
            // requires private WebKit API we won't ship. `isInspectable`
            // is on (BrowserPane.swift), so right-click → Inspect Element
            // is the discovery path. We log a hint when a browser pane is
            // focused so anyone probing ⌥⌘I out of habit finds a
            // breadcrumb in Console. Non-browser panes: silent no-op.
            guard let activeId = appModel.workspaces.activeId,
                  let ws = appModel.workspaces.workspaces.first(where: { $0.id == activeId }),
                  let paneId = ws.activeTab?.paneTree.focusedPaneId,
                  BrowserRegistry.shared.webView(for: paneId) != nil
            else { return }
            Self.log.info("Browser DevTools: right-click → Inspect Element to open Web Inspector (macOS 13.3+).")
        }
    }
}
