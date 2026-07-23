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
import GhosttyKit

/// App-level wrapper around `ghostty_app_t` and the default `ghostty_config_t`.
/// Initialised once at process start; surfaces (terminal panes) attach to it.
@MainActor
final class GhosttyApp {
    static let shared = GhosttyApp()

    let app: ghostty_app_t
    let config: ghostty_config_t
    private lazy var wakeupCoalescer = GhosttyWakeupCoalescer { [weak self] in
        self?.tick()
    }

    private init() {
        // Process-wide ghostty initialisation. Must be called exactly once.
        var argv: [UnsafeMutablePointer<CChar>?] = [nil]
        argv.withUnsafeMutableBufferPointer { _ = ghostty_init(0, $0.baseAddress) }

        // Default config: load ~/.config/ghostty/config (if present) and finalise.
        guard let cfg = ghostty_config_new() else {
            fatalError("ghostty_config_new returned NULL")
        }
        ghostty_config_load_default_files(cfg)
        // Override: ghostty's renderer must not paint the terminal background.
        // The translucent black floor comes from BackgroundView at the window
        // level + GhosttyTerminalView's backing layer; if ghostty paints its
        // own opaque bg the window-opacity slider has no effect inside panes.
        let overrides = "background-opacity = 0\n"
        overrides.withCString { ptr in
            ghostty_config_load_string(cfg, ptr, UInt(strlen(ptr)), "nusto-overrides")
        }
        ghostty_config_finalize(cfg)
        self.config = cfg

        // Userdata for the C callbacks below — opaque pointer to `self`.
        // The singleton lives as long as the process, so passUnretained is safe
        // (no retain/release dance needed across the C boundary).
        let userdata = Unmanaged.passUnretained(GhosttyAppHolder.shared).toOpaque()

        var runtime = ghostty_runtime_config_s(
            userdata: userdata,
            supports_selection_clipboard: false,
            wakeup_cb: { ud in
                guard ud != nil else { return }
                // Marshal back to the main run loop. A burst only needs one
                // app tick; a wakeup produced by that tick schedules the next
                // turn through the coalescer rather than recursing.
                DispatchQueue.main.async {
                    GhosttyApp.shared.wakeupCoalescer.request()
                }
            },
            action_cb: { _, target, action in
                GhosttyApp.handle(action: action, target: target)
                // Always true: ghostty has no host-fallback path for the actions we
                // subscribe to — silent no-op (sink nil) is still "handled" semantically.
                return true
            },
            read_clipboard_cb: { ud, kind, state in
                return GhosttyApp.readClipboard(userdata: ud, kind: kind, state: state)
            },
            confirm_read_clipboard_cb: { _, _, _, _ in
                // We auto-confirm any clipboard read; no security prompt UI yet.
            },
            write_clipboard_cb: { _, kind, content, count, _ in
                GhosttyApp.writeClipboard(kind: kind, content: content, count: count)
            },
            close_surface_cb: { _, _ in
                // Surface signalling close — the per-surface action callback
                // (CHILD_EXITED, CLOSE_TAB, …) is the authoritative path.
                // Nothing to do here in the minimum port.
            }
        )

        guard let app = ghostty_app_new(&runtime, cfg) else {
            fatalError("ghostty_app_new returned NULL")
        }
        self.app = app
    }

    func tick() {
        ghostty_app_tick(app)
    }

    // MARK: - Action handling

    private static func handle(action: ghostty_action_s, target: ghostty_target_s) {
        if action.tag == GHOSTTY_ACTION_RENDER { return }

        // ghostty's action callback fires from inside ghostty_app_tick, which
        // wakeup_cb hops to the main run loop — so we're on the main actor here.
        // Translate to a Swift event with the surface pointer resolved to a pane
        // id, then dispatch synchronously. Sinks may call back into AppKit
        // (NSWorkspace, NSCursor, EnableSecureEventInput) safely; sinks that
        // need to re-enter ghostty (binding_action, set_focus, etc.) must defer
        // one runloop turn — see GhosttyActionDispatcher's doc comment.
        MainActor.assumeIsolated {
            guard let event = GhosttyActionEvent.from(
                action: action,
                target: target,
                paneIdForSurface: { PaneTerminalRegistry.shared.paneId(forSurface: $0) }
            ) else { return }
            GhosttyActionDispatcher.shared.dispatch(event)
        }
    }

    // MARK: - Clipboard bridging

    /// libghostty calls this when a surface asks to read the clipboard —
    /// e.g. the default macOS `super+v → paste_from_clipboard` keybinding
    /// (which is also how synthetic ⌘V events injected by clipboard managers
    /// like Paste / Maccy get handled: they carry no character data, so they
    /// bypass `GhosttyTerminalView.paste()` and rely on this path).
    ///
    /// `userdata` is the asking surface's userdata (its `UserdataBox`), NOT
    /// the app userdata — see `apprt/embedded.zig` where read_clipboard is
    /// invoked with `surface.userdata`. We complete the request
    /// synchronously, mirroring Ghostty's own macOS app.
    private static func readClipboard(userdata: UnsafeMutableRawPointer?,
                                      kind: ghostty_clipboard_e,
                                      state: UnsafeMutableRawPointer?) -> Bool {
        // Only the standard clipboard exists on macOS (we declared
        // supports_selection_clipboard = false).
        guard kind == GHOSTTY_CLIPBOARD_STANDARD,
              let userdata,
              let str = NSPasteboard.general.string(forType: .string) else { return false }
        let box = Unmanaged<TerminalSurface.UserdataBox>.fromOpaque(userdata).takeUnretainedValue()
        guard let surface = box.handle else { return false }
        str.withCString { ptr in
            ghostty_surface_complete_clipboard_request(surface, ptr, state, false)
        }
        return true
    }

    private static func writeClipboard(kind: ghostty_clipboard_e,
                                       content: UnsafePointer<ghostty_clipboard_content_s>?,
                                       count: Int) {
        guard let content, count > 0 else { return }
        let pasteboard: NSPasteboard
        switch kind {
        case GHOSTTY_CLIPBOARD_STANDARD: pasteboard = .general
        default: pasteboard = .general
        }
        // Pick the first text/plain entry (MVP).
        for i in 0..<count {
            let item = content[i]
            guard let dataPtr = item.data else { continue }
            let str = String(cString: dataPtr)
            pasteboard.clearContents()
            pasteboard.setString(str, forType: .string)
            return
        }
    }
}

/// A trivial heap-allocated marker used as the userdata pointer passed to
/// ghostty's runtime callbacks. We never deref it — it just gives us a stable
/// non-nil pointer that survives for the process lifetime. The callbacks
/// themselves reach into `GhosttyApp.shared` directly because the app is a
/// singleton.
private final class GhosttyAppHolder: @unchecked Sendable {
    static let shared = GhosttyAppHolder()
}
