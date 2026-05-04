// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import AppKit

/// Pane id → live `GhosttyTerminalView` lookup. SwiftUI's NSViewRepresentable
/// wraps but doesn't expose the underlying NSView in a way other views can
/// query, so we maintain a side registry: TerminalPane registers on
/// makeNSView and unregisters on dismantleNSView. The registry is what lets
/// per-pane AI detection (PaneAIPoller) ask "what's the foreground PID inside
/// this pane right now?".
@MainActor
final class PaneTerminalRegistry {
    static let shared = PaneTerminalRegistry()

    private var entries: [UUID: WeakRef<GhosttyTerminalView>] = [:]

    private init() {}

    func register(_ view: GhosttyTerminalView, for paneId: UUID) {
        entries[paneId] = WeakRef(view)
    }

    func unregister(_ paneId: UUID) {
        entries.removeValue(forKey: paneId)
    }

    func view(for paneId: UUID) -> GhosttyTerminalView? {
        guard let ref = entries[paneId], let v = ref.value else {
            // Garbage-collect a stale weak entry on read.
            entries[paneId] = nil
            return nil
        }
        return v
    }

    /// All currently-registered pane ids. Used by the poller to iterate
    /// without holding strong references that would block dealloc.
    var paneIds: [UUID] {
        entries.compactMap { (id, ref) in ref.value != nil ? id : nil }
    }
}

private final class WeakRef<T: AnyObject> {
    weak var value: T?
    init(_ value: T) { self.value = value }
}
