// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import AppKit

/// Pane id → live `GhosttyTerminalView` cache.
///
/// **Strong references**: the registry holds the view alive so SwiftUI can
/// freely tear down and re-mount the wrapping NSViewRepresentable (which
/// happens on every tree restructure — split, close-sibling, workspace
/// switch — because the SwiftUI tree above is wrapped in AnyView and
/// can't preserve identity through topology changes). On re-mount,
/// TerminalPane.makeNSView consults the registry and returns the cached
/// view instead of building a fresh one. The PTY survives, scrollback
/// survives, the running claude / codex / shell process keeps going.
///
/// Lifetime: explicitly disposed by `WorkspaceController` when the user
/// closes a pane or workspace. SwiftUI's dismantleNSView is a no-op on
/// purpose — those fire during innocent restructures and would otherwise
/// kill the PTY.
@MainActor
final class PaneTerminalRegistry {
    static let shared = PaneTerminalRegistry()

    private var entries: [UUID: GhosttyTerminalView] = [:]

    private init() {}

    func register(_ view: GhosttyTerminalView, for paneId: UUID) {
        entries[paneId] = view
        view.assignedPaneId = paneId
    }

    /// Tears down the cached view for a pane. Called when the user closes
    /// the pane (or its parent workspace) — the only path that should
    /// kill the underlying PTY.
    func dispose(paneId: UUID) {
        entries.removeValue(forKey: paneId)
        PaneRuntimeRegistry.shared.clearAll(for: paneId)
        SecureInputCoordinator.shared.release(paneId: paneId)
    }

    func view(for paneId: UUID) -> GhosttyTerminalView? {
        entries[paneId]
    }

    /// Reverse lookup: raw libghostty surface pointer → pane id. Used by the
    /// action dispatcher to route surface-scoped events back to a pane.
    /// Returns nil if no live pane hosts a surface with that handle.
    func paneId(forSurface raw: UnsafeMutableRawPointer) -> UUID? {
        for (paneId, view) in entries where view.surfaceHandle == raw {
            return paneId
        }
        return nil
    }

    var paneIds: [UUID] { Array(entries.keys) }
}
