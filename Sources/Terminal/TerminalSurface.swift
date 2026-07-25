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
import Carbon.HIToolbox
import Foundation
import GhosttyKit

/// Sendable shuttle for a raw ghostty surface pointer. The pointer itself
/// is POD (an address); marking the wrapper `@unchecked Sendable` lets us
/// hand it to a `@Sendable` closure without convincing Swift the C surface
/// is thread-safe (it isn't — we still only call ghostty APIs on the
/// closure's destination actor).
private struct SurfacePointerShuttle: @unchecked Sendable {
    let pointer: UnsafeMutableRawPointer
}

/// Per-pane wrapper around a `ghostty_surface_t`. Owns the lifetime of the C
/// surface (and its child PTY process). Routes input from the AppKit hosting
/// view into ghostty, and exposes lifecycle helpers (size / focus / teardown).
@MainActor
final class TerminalSurface {
    /// Heap box handed to libghostty as the surface userdata
    /// (`ghostty_surface_config_s.userdata`). The surface handle only exists
    /// after `ghostty_surface_new` returns, so it can't be baked into the
    /// config — the box is filled in right after creation. libghostty passes
    /// this pointer back to the app-level `read_clipboard_cb`, which needs
    /// the handle to route `ghostty_surface_complete_clipboard_request` to
    /// the asking surface (OSC 52 reads, paste_from_clipboard bindings).
    /// Retained via `passRetained` at config time and released in deinit
    /// AFTER `ghostty_surface_free`, so no callback can ever deref a
    /// deallocated box.
    final class UserdataBox: @unchecked Sendable {
        var handle: ghostty_surface_t?
    }
    private let userdataBox = UserdataBox()

    /// The raw ghostty handle. `nil` after `teardown()`. Marked
    /// `nonisolated(unsafe)` so the deinit (which Swift 6 treats as
    /// nonisolated) can read it; the C surface is thread-safe to free.
    nonisolated(unsafe) private(set) var handle: ghostty_surface_t?

    /// The view that hosts ghostty's render layer. ghostty draws into the
    /// view's underlying CAMetalLayer; we keep a weak reference so we don't
    /// retain-cycle.
    private weak var view: NSView?

    /// Holds C strings alive across the `ghostty_surface_new` call. The
    /// surface_config_s only takes borrowed pointers; ghostty copies the
    /// values internally, but we still need to make sure they're valid for
    /// the duration of the call. `nonisolated(unsafe)` for deinit access.
    nonisolated(unsafe) private var configStrings: [UnsafeMutablePointer<CChar>] = []

    init?(view: NSView,
          command: String? = nil,
          workingDirectory: URL? = nil,
          env: [String: String] = [:]) {
        self.view = view

        var cfg = ghostty_surface_config_new()
        cfg.platform_tag = GHOSTTY_PLATFORM_MACOS
        cfg.platform.macos = ghostty_platform_macos_s(
            nsview: Unmanaged.passUnretained(view).toOpaque()
        )
        // Retained (+1) for ghostty's lifetime; released in deinit after
        // ghostty_surface_free (or on the init-failure path below).
        let userdataPtr = Unmanaged.passRetained(userdataBox).toOpaque()
        cfg.userdata = userdataPtr

        // Initial scale / size — caller updates via setSize/setContentScale
        // once the view is in the window.
        cfg.scale_factor = Double(view.window?.backingScaleFactor ?? 2.0)
        cfg.font_size = 0  // 0 = use config default

        if let command, !command.isEmpty {
            let p = strdup(command)!
            configStrings.append(p)
            cfg.command = UnsafePointer(p)
        }
        if let cwd = workingDirectory {
            let p = strdup(cwd.path)!
            configStrings.append(p)
            cfg.working_directory = UnsafePointer(p)
        }

        // env vars — alloc an array of ghostty_env_var_s
        var envBuf: [ghostty_env_var_s] = []
        for (k, v) in env {
            let kp = strdup(k)!
            let vp = strdup(v)!
            configStrings.append(kp)
            configStrings.append(vp)
            envBuf.append(ghostty_env_var_s(key: UnsafePointer(kp), value: UnsafePointer(vp)))
        }

        let handle: ghostty_surface_t? = envBuf.withUnsafeMutableBufferPointer { buf in
            cfg.env_vars = buf.baseAddress
            cfg.env_var_count = buf.count
            return ghostty_surface_new(GhosttyApp.shared.app, &cfg)
        }

        guard let surface = handle else {
            // ghostty refused — usually missing config or bad command.
            Unmanaged<UserdataBox>.fromOpaque(userdataPtr).release()
            for p in configStrings { free(p) }
            configStrings.removeAll()
            return nil
        }
        self.handle = surface
        userdataBox.handle = surface
        TerminalSurfaceRegistry.shared.register(self, for: surface)
    }

    deinit {
        // Release strdup'd buffers.
        for p in configStrings { free(p) }
        // teardown() must run on the main actor (TerminalSurfaceRegistry is
        // @MainActor); deinit is nonisolated, so hop. The pointer is POD —
        // wrap it in a Sendable shuttle so Swift 6 strict concurrency lets
        // us cross the closure boundary.
        if let h = handle {
            let shuttle = SurfacePointerShuttle(pointer: h)
            let box = userdataBox
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    TerminalSurfaceRegistry.shared.unregister(shuttle.pointer)
                }
                ghostty_surface_free(shuttle.pointer)
                // Balance the passRetained at config time — only safe now
                // that no ghostty callback can fire for this surface.
                // (On the init-failure path this was already released and
                // handle is nil, so we never get here twice.)
                Unmanaged<UserdataBox>.fromOpaque(
                    Unmanaged.passUnretained(box).toOpaque()
                ).release()
            }
        }
    }

    // MARK: - Geometry

    func setSize(width: UInt32, height: UInt32) {
        guard let h = handle else { return }
        ghostty_surface_set_size(h, width, height)
    }

    /// Current grid dimensions (in cells). Returns nil if the surface is torn
    /// down or ghostty hasn't sized it yet.
    func gridSize() -> (cols: Int, rows: Int)? {
        guard let h = handle else { return nil }
        let size = ghostty_surface_size(h)
        guard size.columns > 0, size.rows > 0 else { return nil }
        return (cols: Int(size.columns), rows: Int(size.rows))
    }

    func setContentScale(x: Double, y: Double) {
        guard let h = handle else { return }
        ghostty_surface_set_content_scale(h, x, y)
    }

    // MARK: - Focus

    func setFocus(_ focused: Bool) {
        guard let h = handle else { return }
        ghostty_surface_set_focus(h, focused)
    }

    func setOccluded(_ occluded: Bool) -> TerminalVisibilityResult {
        guard let handle else { return .unavailable }
        ghostty_surface_set_occlusion(handle, occluded)
        return .accepted
    }

    // MARK: - Input

    /// Send raw text to the terminal (e.g. paste, IME commit).
    func sendText(_ text: String) {
        guard let h = handle else { return }
        text.withCString { cstr in
            ghostty_surface_text(h, cstr, UInt(strlen(cstr)))
        }
    }

    /// Update the in-progress IME preedit string. Pass nil (or empty) to
    /// clear. Without this hook, libghostty has no idea a composition is
    /// active and the terminal renders nothing while the user types pinyin
    /// — only the floating candidate window is visible.
    func sendPreedit(_ text: String?) {
        guard let h = handle else { return }
        guard let text, !text.isEmpty else {
            ghostty_surface_preedit(h, nil, 0)
            return
        }
        text.withCString { cstr in
            ghostty_surface_preedit(h, cstr, UInt(strlen(cstr)))
        }
    }

    /// Invoke a ghostty named binding action by its protocol string.
    /// Returns true if ghostty acted on it. The strings are documented in
    /// libghostty (e.g. "start_search", "end_search",
    /// "search:NEEDLE", "navigate_search:next", "navigate_search:previous").
    @discardableResult
    func sendBindingAction(_ name: String) -> Bool {
        guard let h = handle else { return false }
        return name.withCString { cstr in
            ghostty_surface_binding_action(h, cstr, UInt(strlen(cstr)))
        }
    }

    /// Send a key event. `text` is the resolved text the key produces (may be
    /// nil for non-text keys like arrows). `unshiftedCodepoint` is the
    /// codepoint the key would produce with no modifiers — ghostty matches
    /// unicode keybindings (e.g. the default super+v → paste_from_clipboard)
    /// against it when `text` is absent, which is exactly the case for
    /// synthetic events injected by clipboard managers (Paste, Maccy, …)
    /// that carry only a virtual keycode. Returns true if ghostty consumed it.
    @discardableResult
    func sendKey(action: ghostty_input_action_e,
                 mods: ghostty_input_mods_e,
                 keycode: UInt32,
                 text: String?,
                 unshiftedCodepoint: UInt32 = 0) -> Bool {
        guard let h = handle else { return false }
        #if PERFORMANCE_HARNESS
        let performanceToken = PerformanceSwitchTelemetry.shared.pendingInputToken(forSurface: h)
        #endif
        var key = ghostty_input_key_s()
        key.action = action
        key.mods = mods
        key.consumed_mods = ghostty_input_mods_e(rawValue: 0)
        key.keycode = keycode
        key.unshifted_codepoint = unshiftedCodepoint
        key.composing = false
        let accepted: Bool
        if let text {
            accepted = text.withCString { cstr in
                key.text = cstr
                return ghostty_surface_key(h, key)
            }
        } else {
            key.text = nil
            accepted = ghostty_surface_key(h, key)
        }
        #if PERFORMANCE_HARNESS
        if accepted, let performanceToken {
            PerformanceSwitchTelemetry.shared.usableInputAccepted(performanceToken)
        }
        #endif
        return accepted
    }

    func readVisibleText() -> String {
        guard let h = handle else { return "" }
        let selection = visibleViewportSelection()
        var out = ghostty_text_s()
        guard ghostty_surface_read_text(h, selection, &out) else { return "" }
        defer { ghostty_surface_free_text(h, &out) }
        guard let cstr = out.text, out.text_len > 0 else { return "" }
        let data = Data(bytes: cstr, count: Int(out.text_len))
        return String(data: data, encoding: .utf8) ?? ""
    }

    func readScreenText(maxLines: Int) -> String {
        guard let h = handle else { return "" }
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(
                tag: GHOSTTY_POINT_SCREEN,
                coord: GHOSTTY_POINT_COORD_TOP_LEFT,
                x: 0, y: 0
            ),
            bottom_right: ghostty_point_s(
                tag: GHOSTTY_POINT_SCREEN,
                coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT,
                x: 0, y: 0
            ),
            rectangle: false
        )
        var out = ghostty_text_s()
        guard ghostty_surface_read_text(h, selection, &out) else { return "" }
        defer { ghostty_surface_free_text(h, &out) }
        guard let cstr = out.text, out.text_len > 0 else { return "" }
        let data = Data(bytes: cstr, count: Int(out.text_len))
        let full = String(data: data, encoding: .utf8) ?? ""
        return Self.tailLines(full, maxLines: maxLines)
    }

    func readVTScreenText() -> String {
        guard let h = handle else { return "" }
        var out = ghostty_text_s()
        guard ghostty_surface_read_vt_text(h, &out) else { return "" }
        defer { ghostty_surface_free_text(h, &out) }
        guard let cstr = out.text, out.text_len > 0 else { return "" }
        let data = Data(bytes: cstr, count: Int(out.text_len))
        return String(data: data, encoding: .utf8) ?? ""
    }

    // Pure helper — nonisolated so callers (incl. tests) needn't hop to MainActor.
    nonisolated static func tailLines(_ text: String, maxLines: Int) -> String {
        guard maxLines > 0 else { return "" }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count <= maxLines { return text }
        return lines.suffix(maxLines).joined(separator: "\n")
    }

    private func visibleViewportSelection() -> ghostty_selection_s {
        ghostty_selection_s(
            top_left: ghostty_point_s(
                tag: GHOSTTY_POINT_VIEWPORT,
                coord: GHOSTTY_POINT_COORD_TOP_LEFT,
                x: 0,
                y: 0
            ),
            bottom_right: ghostty_point_s(
                tag: GHOSTTY_POINT_VIEWPORT,
                coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT,
                x: 0,
                y: 0
            ),
            rectangle: false
        )
    }

    func sendRemoteEnter() {
        sendVirtualKey(keyCode: UInt32(kVK_Return), text: "\r")
    }

    func sendRemoteEscape() {
        sendVirtualKey(keyCode: UInt32(kVK_Escape), text: "\u{1B}")
    }

    func sendRemoteStop() {
        let mods = ghostty_input_mods_e(rawValue: GHOSTTY_MODS_CTRL.rawValue)
        _ = sendKey(
            action: GHOSTTY_ACTION_PRESS,
            mods: mods,
            keycode: UInt32(kVK_ANSI_C),
            text: "\u{3}"
        )
        _ = sendKey(
            action: GHOSTTY_ACTION_RELEASE,
            mods: mods,
            keycode: UInt32(kVK_ANSI_C),
            text: nil
        )
    }

    func sendRemoteArrowUp() {
        sendVirtualKey(keyCode: UInt32(kVK_UpArrow), text: "\u{1B}[A")
    }

    func sendRemoteArrowDown() {
        sendVirtualKey(keyCode: UInt32(kVK_DownArrow), text: "\u{1B}[B")
    }

    func sendRemoteArrowRight() {
        sendVirtualKey(keyCode: UInt32(kVK_RightArrow), text: "\u{1B}[C")
    }

    func sendRemoteArrowLeft() {
        sendVirtualKey(keyCode: UInt32(kVK_LeftArrow), text: "\u{1B}[D")
    }

    private func sendVirtualKey(keyCode: UInt32, text: String?) {
        let mods = ghostty_input_mods_e(rawValue: 0)
        _ = sendKey(action: GHOSTTY_ACTION_PRESS, mods: mods, keycode: keyCode, text: text)
        _ = sendKey(action: GHOSTTY_ACTION_RELEASE, mods: mods, keycode: keyCode, text: nil)
    }

    // MARK: - Selection

    /// Returns the user's current text selection, or `nil` if nothing is
    /// selected. Wraps `ghostty_surface_read_selection` and the matching
    /// `ghostty_surface_free_text` so callers don't have to touch C memory.
    func readSelection() -> String? {
        guard let h = handle else { return nil }
        guard ghostty_surface_has_selection(h) else { return nil }
        var out = ghostty_text_s()
        guard ghostty_surface_read_selection(h, &out) else { return nil }
        defer { ghostty_surface_free_text(h, &out) }
        guard let cstr = out.text else { return nil }
        let data = Data(bytes: cstr, count: Int(out.text_len))
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Mouse

    @discardableResult
    func sendMouseButton(state: ghostty_input_mouse_state_e,
                         button: ghostty_input_mouse_button_e,
                         mods: ghostty_input_mods_e) -> Bool {
        guard let h = handle else { return false }
        return ghostty_surface_mouse_button(h, state, button, mods)
    }

    func sendMousePos(x: Double, y: Double, mods: ghostty_input_mods_e) {
        guard let h = handle else { return }
        ghostty_surface_mouse_pos(h, x, y, mods)
    }

    func sendMouseScroll(x: Double, y: Double, mods: ghostty_input_scroll_mods_t) {
        guard let h = handle else { return }
        ghostty_surface_mouse_scroll(h, x, y, mods)
    }

    /// True while the running TUI has enabled any mouse-reporting mode
    /// (e.g. \x1b[?1006h). Used by the right-click menu to defer to the
    /// app instead of popping a context menu (matches Ghostty's behavior;
    /// modifier override re-enables the menu).
    var mouseReportingActive: Bool {
        guard let h = handle else { return false }
        return ghostty_surface_mouse_captured(h)
    }

    // MARK: - Lifecycle queries

    var childExited: Bool {
        guard let h = handle else { return true }
        return ghostty_surface_process_exited(h)
    }

    /// Foreground process PID inside this surface's PTY. zsh when idle,
    /// the user's currently-running command (e.g. claude / codex) otherwise.
    var foregroundPID: Int32? {
        guard let h = handle else { return nil }
        let raw = ghostty_surface_foreground_pid(h)
        guard raw > 0, raw <= UInt64(Int32.max) else { return nil }
        return Int32(raw)
    }

    /// TTY device path for the surface's PTY (e.g. `/dev/ttys003`). Hook
    /// scripts launched by claude inherit this controlling terminal, so the
    /// `tty` builtin in the hook returns the same value — that's how we
    /// route hook events back to the originating pane.
    ///
    /// `ghostty_string_s` is a borrowed view over a ghostty-owned buffer;
    /// the docs say it's only valid for the duration of the call, so copy
    /// out into a Swift String immediately.
    var ttyName: String? {
        guard let h = handle else { return nil }
        let s = ghostty_surface_tty_name(h)
        defer { ghostty_string_free(s) }
        guard let cstr = s.ptr, s.len > 0 else { return nil }
        let data = Data(bytes: cstr, count: Int(s.len))
        return String(data: data, encoding: .utf8)
    }

    func refresh() {
        guard let h = handle else { return }
        ghostty_surface_refresh(h)
    }

    func teardown() {
        guard let h = handle else { return }
        TerminalSurfaceRegistry.shared.unregister(h)
        ghostty_surface_free(h)
        handle = nil
        for p in configStrings { free(p) }
        configStrings.removeAll()
    }
}
