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

import XCTest
import AppKit
@testable import Nusto
import GhosttyKit

@MainActor
final class GhosttyActionDispatcherTests: XCTestCase {
    func testTranslate_unknownActionReturnsNil() {
        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_RENDER  // we don't translate render
        let target = ghostty_target_s()

        let event = GhosttyActionEvent.from(
            action: action,
            target: target,
            paneIdForSurface: { _ in nil }
        )
        XCTAssertNil(event)
    }

    func testTranslate_desktopNotification() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

        var notif = ghostty_action_desktop_notification_s()
        "hello".withCString { kPtr in
            "world".withCString { vPtr in
                notif.title = kPtr
                notif.body = vPtr

                var action = ghostty_action_s()
                action.tag = GHOSTTY_ACTION_DESKTOP_NOTIFICATION
                action.action.desktop_notification = notif

                var target = ghostty_target_s()
                target.tag = GHOSTTY_TARGET_SURFACE
                target.target.surface = surfacePtr

                let event = GhosttyActionEvent.from(
                    action: action,
                    target: target,
                    paneIdForSurface: { ptr in
                        XCTAssertEqual(ptr, surfacePtr)
                        return paneId
                    }
                )
                switch event {
                case .desktopNotification(let id, let title, let body):
                    XCTAssertEqual(id, paneId)
                    XCTAssertEqual(title, "hello")
                    XCTAssertEqual(body, "world")
                default:
                    XCTFail("expected desktopNotification, got \(String(describing: event))")
                }
            }
        }
    }

    func testTranslate_openURL_textKind() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

        "https://example.com".withCString { urlPtr in
            var open = ghostty_action_open_url_s()
            open.kind = GHOSTTY_ACTION_OPEN_URL_KIND_TEXT
            open.url = urlPtr
            open.len = UInt(strlen(urlPtr))

            var action = ghostty_action_s()
            action.tag = GHOSTTY_ACTION_OPEN_URL
            action.action.open_url = open

            var target = ghostty_target_s()
            target.tag = GHOSTTY_TARGET_SURFACE
            target.target.surface = surfacePtr

            let event = GhosttyActionEvent.from(
                action: action,
                target: target,
                paneIdForSurface: { _ in paneId }
            )
            switch event {
            case .openURL(let id, let url):
                XCTAssertEqual(id, paneId)
                XCTAssertEqual(url, URL(string: "https://example.com"))
            default:
                XCTFail("expected openURL, got \(String(describing: event))")
            }
        }
    }

    func testTranslate_openURL_htmlKind_producesEvent() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!
        "https://anthropic.com/x.html".withCString { p in
            var open = ghostty_action_open_url_s()
            open.kind = GHOSTTY_ACTION_OPEN_URL_KIND_HTML
            open.url = p
            open.len = UInt(strlen(p))
            var action = ghostty_action_s()
            action.tag = GHOSTTY_ACTION_OPEN_URL
            action.action.open_url = open
            var target = ghostty_target_s()
            target.tag = GHOSTTY_TARGET_SURFACE
            target.target.surface = surfacePtr

            let event = GhosttyActionEvent.from(
                action: action, target: target,
                paneIdForSurface: { _ in paneId })
            switch event {
            case .openURL(let id, let url):
                XCTAssertEqual(id, paneId)
                XCTAssertEqual(url.absoluteString, "https://anthropic.com/x.html")
            default:
                XCTFail("expected openURL, got \(String(describing: event))")
            }
        }
    }

    /// Regression: Ghostty's ⌘+click path fires OPEN_URL with `kind = unknown`
    /// (Surface.zig processLinks → openUrl). The translator used to drop any
    /// non-TEXT kind, which silently swallowed every command-click on a link.
    func testTranslate_openURL_unknownKind_httpsURL() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!
        "https://example.com".withCString { p in
            var open = ghostty_action_open_url_s()
            open.kind = GHOSTTY_ACTION_OPEN_URL_KIND_UNKNOWN
            open.url = p
            open.len = UInt(strlen(p))
            var action = ghostty_action_s()
            action.tag = GHOSTTY_ACTION_OPEN_URL
            action.action.open_url = open
            var target = ghostty_target_s()
            target.tag = GHOSTTY_TARGET_SURFACE
            target.target.surface = surfacePtr

            let event = GhosttyActionEvent.from(
                action: action, target: target,
                paneIdForSurface: { _ in paneId })
            switch event {
            case .openURL(let id, let url):
                XCTAssertEqual(id, paneId)
                XCTAssertEqual(url, URL(string: "https://example.com"))
            default:
                XCTFail("expected openURL, got \(String(describing: event))")
            }
        }
    }

    /// Regression: a ⌘+click on an absolute filesystem path needs to land at
    /// `NSWorkspace.open`, which only accepts URLs with a scheme. A bare
    /// "/Users/.../index.html" through `URL(string:)` gives back a scheme-nil
    /// URL the workspace silently refuses; `URL(filePath:)` produces a real
    /// `file://` URL that opens in the default app.
    func testTranslate_openURL_unknownKind_absolutePath() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!
        let path = "/Users/test/work/report/index.html"
        path.withCString { p in
            var open = ghostty_action_open_url_s()
            open.kind = GHOSTTY_ACTION_OPEN_URL_KIND_UNKNOWN
            open.url = p
            open.len = UInt(strlen(p))
            var action = ghostty_action_s()
            action.tag = GHOSTTY_ACTION_OPEN_URL
            action.action.open_url = open
            var target = ghostty_target_s()
            target.tag = GHOSTTY_TARGET_SURFACE
            target.target.surface = surfacePtr

            let event = GhosttyActionEvent.from(
                action: action, target: target,
                paneIdForSurface: { _ in paneId })
            switch event {
            case .openURL(let id, let url):
                XCTAssertEqual(id, paneId)
                XCTAssertTrue(url.isFileURL, "absolute path should be a file URL, got \(url)")
                XCTAssertEqual(url.path, path)
            default:
                XCTFail("expected openURL, got \(String(describing: event))")
            }
        }
    }

    func testTranslate_paneLookupMissReturnsNil() {
        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_DESKTOP_NOTIFICATION
        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = UnsafeMutableRawPointer(bitPattern: 0xDEAD)
        XCTAssertNil(GhosttyActionEvent.from(
            action: action, target: target,
            paneIdForSurface: { _ in nil }))
    }

    func testTranslate_mouseShape() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_MOUSE_SHAPE
        action.action.mouse_shape = GHOSTTY_MOUSE_SHAPE_TEXT

        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = surfacePtr

        let event = GhosttyActionEvent.from(
            action: action, target: target,
            paneIdForSurface: { _ in paneId })
        switch event {
        case .mouseShape(let id, let shape):
            XCTAssertEqual(id, paneId)
            XCTAssertEqual(shape, GHOSTTY_MOUSE_SHAPE_TEXT)
        default:
            XCTFail("expected mouseShape, got \(String(describing: event))")
        }
    }

    func testTranslate_showChildExited() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

        var c = ghostty_surface_message_childexited_s()
        c.exit_code = 42
        c.timetime_ms = 12345

        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_SHOW_CHILD_EXITED
        action.action.child_exited = c

        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = surfacePtr

        let event = GhosttyActionEvent.from(
            action: action, target: target,
            paneIdForSurface: { _ in paneId })
        switch event {
        case .showChildExited(let id, let exitCode, let runtimeMs):
            XCTAssertEqual(id, paneId)
            XCTAssertEqual(exitCode, 42)
            XCTAssertEqual(runtimeMs, 12345)
        default:
            XCTFail("expected showChildExited, got \(String(describing: event))")
        }
    }

    func testTranslate_progressReport() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

        var p = ghostty_action_progress_report_s()
        p.state = GHOSTTY_PROGRESS_STATE_SET
        p.progress = 75

        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_PROGRESS_REPORT
        action.action.progress_report = p

        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = surfacePtr

        let event = GhosttyActionEvent.from(
            action: action, target: target,
            paneIdForSurface: { _ in paneId })
        switch event {
        case .progressReport(let id, let state, let progress):
            XCTAssertEqual(id, paneId)
            XCTAssertEqual(state, GHOSTTY_PROGRESS_STATE_SET)
            XCTAssertEqual(progress, 75)
        default:
            XCTFail("expected progressReport, got \(String(describing: event))")
        }
    }

    func testTranslate_secureInput_on() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_SECURE_INPUT
        action.action.secure_input = GHOSTTY_SECURE_INPUT_ON

        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = surfacePtr

        let event = GhosttyActionEvent.from(
            action: action, target: target,
            paneIdForSurface: { _ in paneId })
        switch event {
        case .secureInput(let id, let enabled):
            XCTAssertEqual(id, paneId)
            XCTAssertTrue(enabled)
        default:
            XCTFail("expected secureInput, got \(String(describing: event))")
        }
    }

    func testTranslate_secureInput_off() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_SECURE_INPUT
        action.action.secure_input = GHOSTTY_SECURE_INPUT_OFF

        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = surfacePtr

        let event = GhosttyActionEvent.from(
            action: action, target: target,
            paneIdForSurface: { _ in paneId })
        switch event {
        case .secureInput(let id, let enabled):
            XCTAssertEqual(id, paneId)
            XCTAssertFalse(enabled)
        default:
            XCTFail("expected secureInput, got \(String(describing: event))")
        }
    }

    func testTranslate_keyTable_activate() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

        "copy_mode".withCString { namePtr in
            var k = ghostty_action_key_table_s()
            k.tag = GHOSTTY_KEY_TABLE_ACTIVATE
            k.value.activate.name = namePtr
            k.value.activate.len = strlen(namePtr)

            var action = ghostty_action_s()
            action.tag = GHOSTTY_ACTION_KEY_TABLE
            action.action.key_table = k

            var target = ghostty_target_s()
            target.tag = GHOSTTY_TARGET_SURFACE
            target.target.surface = surfacePtr

            let event = GhosttyActionEvent.from(
                action: action, target: target,
                paneIdForSurface: { _ in paneId })
            switch event {
            case .keyTable(let id, let name):
                XCTAssertEqual(id, paneId)
                XCTAssertEqual(name, "copy_mode")
            default:
                XCTFail("expected keyTable, got \(String(describing: event))")
            }
        }
    }

    func testTranslate_keyTable_deactivate() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

        var k = ghostty_action_key_table_s()
        k.tag = GHOSTTY_KEY_TABLE_DEACTIVATE

        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_KEY_TABLE
        action.action.key_table = k

        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = surfacePtr

        let event = GhosttyActionEvent.from(
            action: action, target: target,
            paneIdForSurface: { _ in paneId })
        switch event {
        case .keyTable(let id, let name):
            XCTAssertEqual(id, paneId)
            XCTAssertEqual(name, "")
        default:
            XCTFail("expected keyTable, got \(String(describing: event))")
        }
    }

    func testTranslate_startSearch() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_START_SEARCH

        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = surfacePtr

        let event = GhosttyActionEvent.from(
            action: action, target: target,
            paneIdForSurface: { _ in paneId })
        switch event {
        case .startSearch(let id):
            XCTAssertEqual(id, paneId)
        default:
            XCTFail("expected startSearch, got \(String(describing: event))")
        }
    }

    func testTranslate_endSearch() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_END_SEARCH

        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = surfacePtr

        let event = GhosttyActionEvent.from(
            action: action, target: target,
            paneIdForSurface: { _ in paneId })
        switch event {
        case .endSearch(let id):
            XCTAssertEqual(id, paneId)
        default:
            XCTFail("expected endSearch, got \(String(describing: event))")
        }
    }

    func testTranslate_searchTotal() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

        var st = ghostty_action_search_total_s()
        st.total = 17

        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_SEARCH_TOTAL
        action.action.search_total = st

        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = surfacePtr

        let event = GhosttyActionEvent.from(
            action: action, target: target,
            paneIdForSurface: { _ in paneId })
        switch event {
        case .searchTotal(let id, let total):
            XCTAssertEqual(id, paneId)
            XCTAssertEqual(total, 17)
        default:
            XCTFail("expected searchTotal, got \(String(describing: event))")
        }
    }

    func testTranslate_searchSelected() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

        var ss = ghostty_action_search_selected_s()
        ss.selected = 3

        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_SEARCH_SELECTED
        action.action.search_selected = ss

        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = surfacePtr

        let event = GhosttyActionEvent.from(
            action: action, target: target,
            paneIdForSurface: { _ in paneId })
        switch event {
        case .searchSelected(let id, let selected):
            XCTAssertEqual(id, paneId)
            XCTAssertEqual(selected, 3)
        default:
            XCTFail("expected searchSelected, got \(String(describing: event))")
        }
    }

    // MARK: - Plain-click URL short-circuit gate

    func testShouldShortCircuit_plainClick() {
        XCTAssertTrue(GhosttyTerminalView.shouldShortCircuitURL(modifiers: []))
    }

    func testShouldShortCircuit_shiftOnly_stillShortCircuits() {
        XCTAssertTrue(GhosttyTerminalView.shouldShortCircuitURL(modifiers: [.shift]))
    }

    func testShouldShortCircuit_commandClickGoesThroughGhostty() {
        XCTAssertFalse(GhosttyTerminalView.shouldShortCircuitURL(modifiers: [.command]))
    }

    func testShouldShortCircuit_optionClickIsNotURL() {
        // ⌥+click in terminals is conventionally selection-related; don't
        // hijack it as a URL open even if the cell is hyperlinked.
        XCTAssertFalse(GhosttyTerminalView.shouldShortCircuitURL(modifiers: [.option]))
    }

    func testShouldShortCircuit_controlClickGoesThroughGhostty() {
        // ⌃+click matches ghostty's `ctrlOrSuper` so its OPEN_URL fires
        // already. Our gate excludes ⌃ to avoid double-firing.
        XCTAssertFalse(GhosttyTerminalView.shouldShortCircuitURL(modifiers: [.control]))
    }

    func testTranslate_keyTable_activateZeroLengthName() {
        // ACTIVATE with len == 0 should return an empty-name keyTable event
        // (the translator's `if cstr != nil && len > 0` guard).
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!
        var kt = ghostty_action_key_table_s()
        kt.tag = GHOSTTY_KEY_TABLE_ACTIVATE
        kt.value.activate.name = nil
        kt.value.activate.len = 0

        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_KEY_TABLE
        action.action.key_table = kt

        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = surfacePtr

        let event = GhosttyActionEvent.from(
            action: action, target: target,
            paneIdForSurface: { _ in UUID() }
        )
        switch event {
        case .keyTable(_, let name):
            XCTAssertEqual(name, "")
        default:
            XCTFail("expected keyTable, got \(String(describing: event))")
        }
    }

    func testTranslate_mouseOverLink_enter() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

        "https://anthropic.com".withCString { p in
            var m = ghostty_action_mouse_over_link_s()
            m.url = p
            m.len = strlen(p)

            var action = ghostty_action_s()
            action.tag = GHOSTTY_ACTION_MOUSE_OVER_LINK
            action.action.mouse_over_link = m

            var target = ghostty_target_s()
            target.tag = GHOSTTY_TARGET_SURFACE
            target.target.surface = surfacePtr

            let event = GhosttyActionEvent.from(
                action: action, target: target,
                paneIdForSurface: { _ in paneId })
            switch event {
            case .mouseOverLink(let id, let url):
                XCTAssertEqual(id, paneId)
                XCTAssertEqual(url, "https://anthropic.com")
            default:
                XCTFail("expected mouseOverLink, got \(String(describing: event))")
            }
        }
    }

    func testTranslate_mouseOverLink_leaveNullPointer() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

        var m = ghostty_action_mouse_over_link_s()
        m.url = nil
        m.len = 0

        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_MOUSE_OVER_LINK
        action.action.mouse_over_link = m

        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = surfacePtr

        let event = GhosttyActionEvent.from(
            action: action, target: target,
            paneIdForSurface: { _ in paneId })
        switch event {
        case .mouseOverLink(let id, let url):
            XCTAssertEqual(id, paneId)
            XCTAssertNil(url, "null pointer should map to nil URL (mouse left link)")
        default:
            XCTFail("expected mouseOverLink, got \(String(describing: event))")
        }
    }

    func testTranslate_mouseOverLink_zeroLength() {
        let paneId = UUID()
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

        "ignored".withCString { p in
            var m = ghostty_action_mouse_over_link_s()
            m.url = p
            m.len = 0  // len == 0 → also "left link" even if pointer non-null

            var action = ghostty_action_s()
            action.tag = GHOSTTY_ACTION_MOUSE_OVER_LINK
            action.action.mouse_over_link = m

            var target = ghostty_target_s()
            target.tag = GHOSTTY_TARGET_SURFACE
            target.target.surface = surfacePtr

            let event = GhosttyActionEvent.from(
                action: action, target: target,
                paneIdForSurface: { _ in paneId })
            switch event {
            case .mouseOverLink(_, let url):
                XCTAssertNil(url, "zero len should map to nil URL")
            default:
                XCTFail("expected mouseOverLink, got \(String(describing: event))")
            }
        }
    }

    func testTranslate_keyTable_deactivateAll() {
        let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!
        var kt = ghostty_action_key_table_s()
        kt.tag = GHOSTTY_KEY_TABLE_DEACTIVATE_ALL

        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_KEY_TABLE
        action.action.key_table = kt

        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = surfacePtr

        let event = GhosttyActionEvent.from(
            action: action, target: target,
            paneIdForSurface: { _ in UUID() }
        )
        switch event {
        case .keyTable(_, let name):
            XCTAssertEqual(name, "")
        default:
            XCTFail("expected keyTable, got \(String(describing: event))")
        }
    }
}
