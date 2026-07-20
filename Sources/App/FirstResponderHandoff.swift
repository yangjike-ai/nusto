// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import AppKit

/// P3.8: first-responder handoff on tab / workspace activation change.
///
/// Before accumulate-mounting, switching tabs unmounted the old pane tree
/// and AppKit picked a new first responder on its own. With P3 the hidden
/// tab's `GhosttyTerminalView` stays mounted and stays first responder, so
/// keystrokes — and ⌘V, which GhosttyTerminalView gates on
/// `window?.firstResponder === self` — would go into a hidden PTY. On every
/// activation change we inspect each window's first responder; if it belongs
/// to a pane that is no longer visible, focus moves to the newly active
/// tab's focused pane.
@MainActor
enum FirstResponderHandoff {

    /// Entry point for ContentView's onChange handlers. Defers one runloop
    /// turn: on a tab's first activation the new tree's NSViews are only
    /// realized during the same view update that fired the onChange, so
    /// `PaneTerminalRegistry.view(for:)` can still be stale if we ran
    /// synchronously.
    static func scheduleHandoff(
        workspaces: WorkspaceController,
        registry: PaneTerminalRegistry = .shared
    ) {
        DispatchQueue.main.async {
            for window in NSApp.windows {
                handoffIfNeeded(in: window, workspaces: workspaces, registry: registry)
            }
        }
    }

    /// Moves `window`'s first responder to the active tab's focused pane view
    /// when the current responder belongs to a now-hidden pane. No-op when
    /// the responder is unrelated to any terminal (palette, sidebar rename
    /// field, settings) or already inside the visible tab.
    static func handoffIfNeeded(
        in window: NSWindow,
        workspaces: WorkspaceController,
        registry: PaneTerminalRegistry
    ) {
        guard let responder = window.firstResponder,
              let ownerPaneId = owningPaneId(of: responder, workspaces: workspaces, registry: registry)
        else { return }
        guard let ws = workspaces.workspaces.first(where: { $0.id == workspaces.activeId }),
              let tab = ws.activeTab else { return }
        let visiblePaneIds = Set(tab.paneTree.allPaneIds)
        guard !visiblePaneIds.contains(ownerPaneId) else { return }
        let targetPaneId = tab.paneTree.focusedPaneId ?? tab.paneTree.allPaneIds.first
        guard let target = targetPaneId.flatMap({ registry.view(for: $0) }) else {
            // Active tab is empty (EmptyWorkspaceView) or its view isn't
            // realized yet — just resign so nothing hidden keeps focus.
            window.makeFirstResponder(nil)
            return
        }
        // Multi-window: the registry is app-global and one NSView can only
        // live in one window, so the target may currently be hosted in a
        // different window (documented view-teleport limitation). Never
        // attach this window's keyboard to another window's PTY.
        guard target.window === window else {
            window.makeFirstResponder(nil)
            return
        }
        window.makeFirstResponder(target)
    }

    /// Maps a responder to the pane whose terminal view hosts it, or nil when
    /// the responder has nothing to do with any terminal surface.
    ///
    /// The responder is unwrapped through the shared field editor first:
    /// while a text field (e.g. the pane search field) is being edited,
    /// `window.firstResponder` is the field editor NSTextView and its
    /// delegate is the view being edited.
    ///
    /// We then walk the superview chain and stop at the first ancestor whose
    /// subtree contains registered terminal views. For a terminal responder
    /// that's the view itself (`isDescendant(of:)` counts identity); for a
    /// pane search field it's the leaf container that also holds the pane's
    /// GhosttyTerminalView, which attributes the field to the right tab. The
    /// attribution is only accepted when every hit lives in ONE tab — a
    /// browser-only tab has no terminal in its subtree, so the first hit
    /// would be a higher container mixing several tabs' views and ownership
    /// would be a guess. In that case we leave focus alone (typing into a
    /// hidden browser URL field is harmless compared to pasting into a
    /// hidden PTY).
    static func owningPaneId(
        of responder: NSResponder,
        workspaces: WorkspaceController,
        registry: PaneTerminalRegistry
    ) -> UUID? {
        let start: NSView?
        if let editor = responder as? NSTextView, editor.isFieldEditor,
           let edited = editor.delegate as? NSView {
            start = edited
        } else {
            start = responder as? NSView
        }
        guard var cursor = start else { return nil }
        while true {
            var hits: [UUID] = []
            for paneId in registry.paneIds {
                if let view = registry.view(for: paneId), view.isDescendant(of: cursor) {
                    hits.append(paneId)
                }
            }
            if !hits.isEmpty {
                let tabIds = Set(hits.compactMap { paneId -> UUID? in
                    for ws in workspaces.workspaces {
                        if let tab = ws.tabs.first(where: { $0.paneTree.allPaneIds.contains(paneId) }) {
                            return tab.id
                        }
                    }
                    return nil
                })
                guard tabIds.count == 1, let owner = hits.first else { return nil }
                return owner
            }
            guard let next = cursor.superview else { return nil }
            cursor = next
        }
    }
}
