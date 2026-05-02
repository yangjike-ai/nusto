// nusto - AGPL-3.0+ — Adapted for nusto from manaflow-ai/cmux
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
//
// MINIMAL STUB for Plan 1, Task 11. cmux's GhosttyTerminalView.swift is ~13K
// lines and depends on Sentry / Bonsplit / cmuxDebugLog. A full port is out of
// scope for this task. This stub:
//
//   * Subclasses NSView so it can be returned from NSViewRepresentable.
//   * Implements the call-site surface required by TerminalPane:
//       - init() (no-arg)
//       - start(executable:args:cwd:env:)
//       - sendInput(_:)
//       - resize(rows:cols:)
//   * Renders a flat black background (a placeholder for the future libghostty
//     surface).
//   * Does NOT spawn any process and does NOT initialize a libghostty surface.
//     Real PTY + ghostty_surface_new wiring is deferred to a later plan.
//
// Explicitly NOT included (per Task 11 Step 2):
//   - Notification routing
//   - cmuxDebugLog
//   - Drag-and-drop
//   - SurfaceSearchOverlay
//   - Sentry / Bonsplit dependencies

import AppKit
import Foundation
import GhosttyKit

@MainActor
final class GhosttyTerminalView: NSView {
    /// Receives lifecycle + I/O events from a live ghostty surface. No-op in
    /// this stub but kept on the API surface so the type can grow into the
    /// real implementation without breaking call sites.
    protocol Delegate: AnyObject {
        func terminalView(_ view: GhosttyTerminalView, didReceiveOutput data: Data)
        func terminalView(_ view: GhosttyTerminalView, didExitWithStatus status: Int32)
    }

    weak var delegate: Delegate?

    /// Captured config from the most recent `start(...)` call. Useful for
    /// debugging and for the real implementation to read.
    private(set) var executable: String?
    private(set) var args: [String] = []
    private(set) var cwd: URL?
    private(set) var env: [String: String] = [:]

    /// Cached PTY geometry. Updated by `resize(rows:cols:)`.
    private(set) var rows: Int = 24
    private(set) var cols: Int = 80

    // MARK: - Lifecycle

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GhosttyTerminalView does not support NSCoder.")
    }

    // MARK: - Public API (call surface for TerminalPane)

    /// Launch the supplied executable inside the surface. STUB: records the
    /// arguments and prints a debug trace; does NOT actually spawn a process.
    func start(
        executable: String,
        args: [String] = [],
        cwd: URL? = nil,
        env: [String: String] = [:]
    ) {
        self.executable = executable
        self.args = args
        self.cwd = cwd
        self.env = env

        let argString = args.joined(separator: " ")
        let cwdString = cwd?.path ?? "(default)"
        print("[nusto] GhosttyTerminalView.start (stub): \(executable) \(argString) cwd=\(cwdString)")
    }

    /// Forward keystrokes to the running PTY. STUB: no-op.
    func sendInput(_ data: Data) {
        _ = data
        // Real implementation will call ghostty_surface_text / write to PTY.
    }

    /// Notify the surface its visible geometry changed. STUB: caches values.
    func resize(rows: Int, cols: Int) {
        self.rows = rows
        self.cols = cols
        // Real implementation will call ghostty_surface_set_size.
    }

    // MARK: - NSView overrides

    override var isFlipped: Bool { true }

    override var acceptsFirstResponder: Bool { true }
}
