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
import Carbon.HIToolbox

/// Refcounted wrapper around `EnableSecureEventInput` / `DisableSecureEventInput`.
/// Multiple panes may hold secure input simultaneously (e.g. two `sudo`
/// prompts); we only call Enable when a holding pane actually has keyboard
/// focus and Disable when the last focused holder resigns — leaving secure
/// input on past nusto's lifetime is bad for the user, so an explicit
/// `releaseAll()` runs at app teardown.
///
/// Two gates, mirroring Ghostty's own macOS app (`SecureInput.swift`):
///
/// - Focus: secure input is process-wide, and while it is on macOS refuses
///   to deliver synthetic keystrokes injected by other processes (clipboard
///   managers like Paste / Maccy paste via a synthetic ⌘V). Enabling it for
///   an unfocused background pane would silently break paste into every
///   other pane, so we enable only while a password-state pane is first
///   responder.
/// - App active: secure input must not leak onto other apps, so we release
///   on resign-active and re-apply on become-active.
///
/// Test injection points (`enable` / `disable` closures) let unit tests
/// verify counting without touching the real Carbon API.
final class SecureInputCoordinator {
    // `nonisolated(unsafe)` because the class isn't Sendable (mutable
    // `holders` set), but in practice every call site is on the main
    // actor — sinks fire from `GhosttyApp.handle` (main), `dispose` is
    // @MainActor on `PaneTerminalRegistry`, and the app-terminate
    // release runs on the main thread. Tests construct their own
    // instance, not the singleton, so the unsafe marker is scoped tight.
    nonisolated(unsafe) static let shared = SecureInputCoordinator()

    /// Panes whose PTY currently looks like a password prompt
    /// (canonical + no-echo termios heuristic from libghostty).
    private var holders: Set<UUID> = []
    /// Panes that currently hold keyboard focus (first responder).
    private var focusedPanes: Set<UUID> = []
    /// Whether the app is active. Secure input is released while inactive.
    private var appActive = true
    /// Whether `EnableSecureEventInput` is currently in effect.
    private var enabled = false
    private let enable: () -> Void
    private let disable: () -> Void

    init(enable: @escaping () -> Void = { EnableSecureEventInput() },
         disable: @escaping () -> Void = { DisableSecureEventInput() }) {
        self.enable = enable
        self.disable = disable
    }

    func acquire(paneId: UUID) {
        holders.insert(paneId)
        apply()
    }

    func release(paneId: UUID) {
        holders.remove(paneId)
        apply()
    }

    /// Called from `GhosttyTerminalView` first-responder transitions.
    func setFocused(_ focused: Bool, paneId: UUID) {
        if focused {
            focusedPanes.insert(paneId)
        } else {
            focusedPanes.remove(paneId)
        }
        apply()
    }

    /// Called from the app delegate's become/resign-active hooks.
    func setAppActive(_ active: Bool) {
        appActive = active
        apply()
    }

    /// Force-release every holder. Called at app teardown so secure
    /// input doesn't leak past nusto's lifetime.
    func releaseAll() {
        holders.removeAll()
        apply()
    }

    /// Secure input is wanted iff the app is active and at least one
    /// password-state pane is focused.
    private var desired: Bool {
        appActive && !holders.isDisjoint(with: focusedPanes)
    }

    private func apply() {
        guard enabled != desired else { return }
        if desired {
            enable()
        } else {
            disable()
        }
        enabled = desired
    }
}
