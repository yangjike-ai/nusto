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

/// Swift-native, testable mirror of the `ghostty_action_s` cases nusto cares
/// about. Each case carries the resolved `paneId` (looked up from
/// `ghostty_target_s.surface`) so downstream code never sees raw C pointers.
enum GhosttyActionEvent {
    case desktopNotification(paneId: UUID, title: String, body: String)
    case openURL(paneId: UUID, url: URL)
    case mouseShape(paneId: UUID, shape: ghostty_action_mouse_shape_e)
    /// Cursor entered (`url != nil`) or left (`url == nil`) a hyperlinked
    /// cell. Used to track the "currently hovered URL" so a plain click
    /// (no ⌘ / ⌥) can short-circuit to our existing OPEN_URL sink without
    /// requiring the modifier ghostty hardcodes for `link`.
    case mouseOverLink(paneId: UUID, url: String?)
    case showChildExited(paneId: UUID, exitCode: UInt32, runtimeMs: UInt64)
    case progressReport(paneId: UUID, state: ghostty_action_progress_report_state_e, progress: Int8)
    case secureInput(paneId: UUID, enabled: Bool)
    /// `name` is the activated key table's identifier (e.g. "copy_mode" or
    /// "default") when tag is ACTIVATE. Empty string means deactivated /
    /// returned to the default table.
    case keyTable(paneId: UUID, name: String)
    case startSearch(paneId: UUID)
    case endSearch(paneId: UUID)
    case searchTotal(paneId: UUID, total: Int)
    case searchSelected(paneId: UUID, selected: Int)

    /// Translate a libghostty action into the Swift event, resolving the
    /// surface pointer via the supplied closure. Returns `nil` for actions
    /// nusto doesn't subscribe to.
    static func from(
        action: ghostty_action_s,
        target: ghostty_target_s,
        paneIdForSurface: (UnsafeMutableRawPointer) -> UUID?
    ) -> GhosttyActionEvent? {
        guard target.tag == GHOSTTY_TARGET_SURFACE,
              let surface = target.target.surface,
              let paneId = paneIdForSurface(surface) else {
            return nil
        }

        switch action.tag {
        case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
            let n = action.action.desktop_notification
            let title = n.title.flatMap { String(cString: $0) } ?? ""
            let body  = n.body.flatMap  { String(cString: $0) } ?? ""
            return .desktopNotification(paneId: paneId, title: title, body: body)

        case GHOSTTY_ACTION_OPEN_URL:
            // Accept any `kind` (UNKNOWN / TEXT / HTML). Ghostty's link-click
            // path (Surface.zig processLinks → openUrl) sends `kind = .unknown`,
            // so requiring TEXT here silently drops every ⌘+click on a URL.
            let o = action.action.open_url
            guard let cstr = o.url else { return nil }
            let raw = String(data: Data(bytes: cstr, count: Int(o.len)),
                             encoding: .utf8) ?? ""
            guard let url = parseOpenURL(raw) else { return nil }
            return .openURL(paneId: paneId, url: url)

        case GHOSTTY_ACTION_MOUSE_SHAPE:
            return .mouseShape(paneId: paneId, shape: action.action.mouse_shape)

        case GHOSTTY_ACTION_MOUSE_OVER_LINK:
            // ghostty fires this whenever the cursor enters or leaves a
            // hyperlinked cell. A null `url` pointer or zero `len` means
            // "left a link" — emit a nil URL so the view can clear its
            // tracking state.
            let m = action.action.mouse_over_link
            if let cstr = m.url, m.len > 0 {
                let s = String(data: Data(bytes: cstr, count: Int(m.len)),
                               encoding: .utf8) ?? ""
                return .mouseOverLink(paneId: paneId, url: s.isEmpty ? nil : s)
            }
            return .mouseOverLink(paneId: paneId, url: nil)

        case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
            let c = action.action.child_exited
            // NOTE: upstream ghostty.h has a typo on the field name —
            // it's `timetime_ms`, not `runtime_ms`. Don't fix it locally;
            // libghostty layout depends on the typo'd name.
            return .showChildExited(paneId: paneId,
                                    exitCode: c.exit_code,
                                    runtimeMs: c.timetime_ms)

        case GHOSTTY_ACTION_PROGRESS_REPORT:
            let p = action.action.progress_report
            return .progressReport(paneId: paneId, state: p.state, progress: p.progress)

        case GHOSTTY_ACTION_SECURE_INPUT:
            // The C enum has ON / OFF / TOGGLE. TOGGLE shouldn't appear at
            // this layer (libghostty resolves it to ON/OFF before notifying);
            // treat any non-OFF value as "enabled".
            let v = action.action.secure_input
            return .secureInput(paneId: paneId, enabled: v != GHOSTTY_SECURE_INPUT_OFF)

        case GHOSTTY_ACTION_KEY_TABLE:
            let k = action.action.key_table
            switch k.tag {
            case GHOSTTY_KEY_TABLE_ACTIVATE:
                // Name is a borrowed pointer; copy out into a Swift String.
                let activate = k.value.activate
                let name: String
                if let cstr = activate.name, activate.len > 0 {
                    name = String(data: Data(bytes: cstr, count: Int(activate.len)),
                                  encoding: .utf8) ?? ""
                } else {
                    name = ""
                }
                return .keyTable(paneId: paneId, name: name)
            default:
                // DEACTIVATE / DEACTIVATE_ALL → empty name = back to default.
                return .keyTable(paneId: paneId, name: "")
            }

        case GHOSTTY_ACTION_START_SEARCH:
            return .startSearch(paneId: paneId)

        case GHOSTTY_ACTION_END_SEARCH:
            return .endSearch(paneId: paneId)

        case GHOSTTY_ACTION_SEARCH_TOTAL:
            return .searchTotal(paneId: paneId, total: action.action.search_total.total)

        case GHOSTTY_ACTION_SEARCH_SELECTED:
            return .searchSelected(paneId: paneId, selected: action.action.search_selected.selected)

        default:
            return nil
        }
    }

    /// Resolve a libghostty OPEN_URL payload to a URL openable by AppKit.
    /// Mirrors upstream Ghostty's macOS apprt: prefer strict parse, then
    /// percent-encoded parse for spaces/unicode, finally treat scheme-less
    /// input as a file path so `NSWorkspace.open` actually launches it
    /// (otherwise raw "/Users/.../index.html" yields a scheme-nil URL that
    /// the workspace silently refuses).
    static func parseOpenURL(_ raw: String) -> URL? {
        if let u = URL(string: raw), u.scheme != nil { return u }
        if let encoded = raw.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed),
           let u = URL(string: encoded), u.scheme != nil {
            return u
        }
        guard !raw.isEmpty else { return nil }
        let expanded = NSString(string: raw).expandingTildeInPath
        return URL(filePath: expanded)
    }
}
