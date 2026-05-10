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

import Foundation
import GhosttyKit

/// Routes translated `GhosttyActionEvent` values to feature-specific sinks.
/// One singleton per process; sinks register at app startup (`AppModel.init`)
/// and stay set for the process lifetime. Default-nil sinks no-op the
/// matching action, which is the right behaviour while the per-feature
/// tasks land incrementally.
///
/// **Re-entrancy:** `dispatch` is called inside `ghostty_app_tick` via the
/// C action callback. Sinks that re-enter ghostty (binding_action,
/// set_focus, any `ghostty_surface_*` mutator) must defer one runloop turn
/// (`DispatchQueue.main.async { ... }`) to avoid undefined behaviour.
/// AppKit calls (NSWorkspace, NSCursor, EnableSecureEventInput) are safe inline.
@MainActor
final class GhosttyActionDispatcher {
    static let shared = GhosttyActionDispatcher()
    private init() {}

    var notificationSink: ((UUID, String, String) -> Void)?
    var openURLSink: ((URL, UUID) -> Void)?
    var mouseShapeSink: ((UUID, ghostty_action_mouse_shape_e) -> Void)?
    /// Cursor entered (`url != nil`) or left (`url == nil`) a hyperlink.
    /// Wired up to track the currently-hovered URL so plain-click can
    /// short-circuit to `openURLSink` without ⌘.
    var mouseOverLinkSink: ((UUID, String?) -> Void)?
    var childExitedSink: ((UUID, UInt32, UInt64) -> Void)?
    var progressSink: ((UUID, ghostty_action_progress_report_state_e, Int8) -> Void)?
    var secureInputSink: ((UUID, Bool) -> Void)?
    var keyTableSink: ((UUID, String) -> Void)?
    var startSearchSink: ((UUID) -> Void)?
    var endSearchSink: ((UUID) -> Void)?
    var searchTotalSink: ((UUID, Int) -> Void)?
    var searchSelectedSink: ((UUID, Int) -> Void)?

    func dispatch(_ event: GhosttyActionEvent) {
        switch event {
        case .desktopNotification(let id, let title, let body):
            notificationSink?(id, title, body)
        case .openURL(let paneId, let url):
            openURLSink?(url, paneId)
        case .mouseShape(let id, let shape):
            mouseShapeSink?(id, shape)
        case .mouseOverLink(let id, let url):
            mouseOverLinkSink?(id, url)
        case .showChildExited(let id, let code, let ms):
            childExitedSink?(id, code, ms)
        case .progressReport(let id, let state, let progress):
            progressSink?(id, state, progress)
        case .secureInput(let id, let enabled):
            secureInputSink?(id, enabled)
        case .keyTable(let id, let name):
            keyTableSink?(id, name)
        case .startSearch(let id):
            startSearchSink?(id)
        case .endSearch(let id):
            endSearchSink?(id)
        case .searchTotal(let id, let total):
            searchTotalSink?(id, total)
        case .searchSelected(let id, let selected):
            searchSelectedSink?(id, selected)
        }
    }
}
