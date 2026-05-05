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
/// prompts); we only call Enable on the first acquire and Disable when
/// the last pane releases — leaving secure input on past nusto's lifetime
/// is bad for the user, so an explicit `releaseAll()` runs at app teardown.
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

    private var holders: Set<UUID> = []
    private let enable: () -> Void
    private let disable: () -> Void

    init(enable: @escaping () -> Void = { EnableSecureEventInput() },
         disable: @escaping () -> Void = { DisableSecureEventInput() }) {
        self.enable = enable
        self.disable = disable
    }

    func acquire(paneId: UUID) {
        let wasEmpty = holders.isEmpty
        let (inserted, _) = holders.insert(paneId)
        if wasEmpty && inserted {
            enable()
        }
    }

    func release(paneId: UUID) {
        guard holders.contains(paneId) else { return }
        holders.remove(paneId)
        if holders.isEmpty {
            disable()
        }
    }

    /// Force-release every holder. Called at app teardown so secure
    /// input doesn't leak past nusto's lifetime.
    func releaseAll() {
        if !holders.isEmpty {
            holders.removeAll()
            disable()
        }
    }
}
