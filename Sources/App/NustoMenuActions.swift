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
import Foundation

/// `@objc` selector targets for the main menu. The instance lives on the
/// AppDelegate as `menuActions`. Each method posts a notification that
/// AppModel (or another observer) routes to the focused workspace/pane —
/// the same fan-out the existing right-click pane menu uses.
@MainActor
final class NustoMenuActions: NSObject {

    @objc func newWindow(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoNewWindow, object: nil)
    }

    @objc func newPane(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoNewPane, object: nil)
    }

    @objc func splitRight(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoSplitRight, object: nil)
    }

    @objc func splitDown(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoSplitDown, object: nil)
    }

    @objc func closePane(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoClosePane, object: nil)
    }

    @objc func closeOtherPanes(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoCloseOtherPanes, object: nil)
    }

    @objc func closeAllPanes(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoCloseAllPanesInWorkspace, object: nil)
    }

    @objc func undoLastPaneClose(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoUndoClosePane, object: nil)
    }

    @objc func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.show()
    }
}
