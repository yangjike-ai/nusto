// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import Combine

/// Per-pane AI session detector. Every `pollInterval`, asks each registered
/// pane for its PTY's foreground PID via `ghostty_surface_foreground_pid`.
/// If the (pane → pid) snapshot is unchanged, no further work happens. Only
/// when a pane's foreground process changes (user runs / exits claude /
/// codex / etc.) do we resolve names + cwd via libproc and update the
/// PaneAIRegistry.
///
/// Steady-state cost: one ghostty function call per pane per tick. Per
/// 10-pane workstation that's ~10 ns × 10 = effectively zero. Only the
/// resolve path (proc_pidpath + proc_pidinfo) runs on actual transitions,
/// so the typical idle workstation does nothing measurable.
@MainActor
final class PaneAIPoller: ObservableObject {
    private let registry: PaneAIRegistry
    private let terminals: PaneTerminalRegistry

    private let pollInterval: TimeInterval = 1.5

    private var timer: Timer?
    private var lastPids: [UUID: Int32] = [:]

    init(
        registry: PaneAIRegistry = .shared,
        terminals: PaneTerminalRegistry = .shared
    ) {
        self.registry = registry
        self.terminals = terminals
    }

    func start() {
        guard timer == nil else { return }
        // First scan fires synchronously so the registry isn't empty for
        // the ~1.5s after launch (otherwise the sidebar shows no AI rows
        // until the first scheduled tick).
        scanIfChanged(force: true)
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scanIfChanged() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Run a scan immediately regardless of the snapshot tripwire. External
    /// signals — codex FSEvent on `~/.codex/sessions`, future hook events —
    /// call this to short-circuit the polling latency.
    func kick() {
        scanIfChanged(force: true)
    }

    private func scanIfChanged(force: Bool = false) {
        var pids: [UUID: Int32] = [:]
        for paneId in terminals.paneIds {
            guard let view = terminals.view(for: paneId),
                  let pid = view.foregroundPID else { continue }
            pids[paneId] = pid
        }
        if !force, pids == lastPids { return }
        lastPids = pids
        resolve(pids: pids)
    }

    private func resolve(pids: [UUID: Int32]) {
        var kinds: [UUID: AIKind] = [:]
        var cwds: [UUID: String] = [:]
        for (paneId, pid) in pids {
            let topName = ProcUtils.processName(pid: pid)
            if let kind = AIKind.detect(executable: topName) {
                kinds[paneId] = kind
                if let cwd = ProcUtils.processCwd(pid: pid) {
                    cwds[paneId] = cwd
                }
                continue
            }
            // Wrapper case (node/bun/python/...): walk one level of children.
            // Codex installed via npm is `#!/usr/bin/env node` calling spawn()
            // on the real Rust binary; the PTY foreground PID is `node`,
            // not `codex`. Look one level deeper for the actual AI binary.
            for childPID in ProcUtils.childPIDs(of: pid) {
                let childName = ProcUtils.processName(pid: childPID)
                guard let kind = AIKind.detect(executable: childName) else { continue }
                kinds[paneId] = kind
                if let cwd = ProcUtils.processCwd(pid: childPID) {
                    cwds[paneId] = cwd
                }
                break
            }
        }
        registry.updateAll(kinds: kinds, cwds: cwds)
    }
}
