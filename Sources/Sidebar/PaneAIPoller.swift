// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import Combine
import os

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
    private static let log = Logger(subsystem: "app.nusto", category: "ai-detect")

    private var timer: Timer?
    private var lastPids: [UUID: Int32] = [:]
    private var firstSeenPids: [UUID: Date] = [:]
    private var loggedUnresolved: Set<UUID> = []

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

    private static let shellNames: Set<String> = [
        "zsh", "bash", "fish", "sh", "dash", "tcsh", "csh", "ksh"
    ]

    private func scanIfChanged(force: Bool = false) {
        var pids: [UUID: Int32] = [:]
        var busy: [UUID: Bool] = [:]
        for paneId in terminals.paneIds {
            guard let view = terminals.view(for: paneId),
                  let pid = view.foregroundPID else {
                busy[paneId] = false
                continue
            }
            pids[paneId] = pid
            busy[paneId] = computeBusy(pid: pid)
        }
        // Busy needs to refresh every tick — a pane can flip in/out of
        // busy without its foreground PID changing (an AI agent spawning
        // and reaping a tool subprocess between ticks).
        registry.applyBusy(busy)
        let pidsChanged = (pids != lastPids)
        if force || pidsChanged {
            let previousPids = lastPids
            lastPids = pids
            resolve(pids: pids, previousPids: previousPids)
        }
        emitUnresolvedDiagnostics(pids: pids)
    }

    /// Emit a single os_log line per pane that's been alive ≥5s without
    /// any detection layer (L1/L2/L3 poller, L4 hook, L5 status-line)
    /// setting an aiKind. Spam-guarded — once logged for a pane, no more
    /// lines for that pane until it disappears from the live set.
    private func emitUnresolvedDiagnostics(pids: [UUID: Int32]) {
        let now = Date()
        // Track first-seen for any new pane.
        for paneId in pids.keys where firstSeenPids[paneId] == nil {
            firstSeenPids[paneId] = now
        }
        // Drop entries for panes that disappeared so a future re-spawn
        // gets a fresh 5s grace + can re-emit.
        for paneId in firstSeenPids.keys where pids[paneId] == nil {
            firstSeenPids.removeValue(forKey: paneId)
            loggedUnresolved.remove(paneId)
        }
        for (paneId, firstSeen) in firstSeenPids {
            guard !loggedUnresolved.contains(paneId) else { continue }
            guard registry.aiKindByPaneId[paneId] == nil else { continue }
            guard now.timeIntervalSince(firstSeen) >= 5 else { continue }
            let pid = pids[paneId] ?? 0
            let name = ProcUtils.processName(pid: pid)
            let firstArgs = ProcUtils.processArgs(pid: pid).prefix(3).joined(separator: " ")
            let children = ProcUtils.childPIDs(of: pid)
                .map { ProcUtils.processName(pid: $0) }
                .joined(separator: ",")
            Self.log.info(
                """
                unresolved pane=\(paneId.uuidString, privacy: .public) \
                pid=\(pid) name=\(name, privacy: .public) \
                args=\(firstArgs, privacy: .public) children=[\(children, privacy: .public)]
                """
            )
            loggedUnresolved.insert(paneId)
        }
    }

    /// "Pane is running a task" heuristic.
    ///
    /// `pid` is the PTY's foreground process — what `tcgetpgrp` reports.
    /// During a claude / codex tool call, that's the *tool subprocess*
    /// (e.g. `bash`), not the AI itself, because the tool's process
    /// group has temporarily taken the foreground. So we walk **up**
    /// the parent chain looking for an AI ancestor:
    ///
    ///   • AI ancestor at depth 0 (foregroundPID *is* the AI) → idle.
    ///     The AI is at its prompt, waiting for input.
    ///   • AI ancestor at depth ≥ 1 (foregroundPID is a tool descendant
    ///     of the AI) → busy.
    ///   • No AI in ancestry → look one level *down*: a wrapper
    ///     (`node` / `bun` launching the AI binary) might have the AI
    ///     as a child. Recurse on the child.
    ///   • Otherwise: plain shell pane. Idle iff the foreground PID is
    ///     a shell, busy iff it's a long-running command (npm install,
    ///     etc. — these don't surface in the AI sidebar but the busy
    ///     map is still consulted for them).
    private func computeBusy(pid: Int32) -> Bool {
        if let depth = aiAncestorDepth(from: pid) {
            return depth > 0
        }

        // No AI ancestor. Try wrapper case: foregroundPID may be a
        // launcher (node/bun) and the AI binary is a direct child.
        for childPID in ProcUtils.childPIDs(of: pid) {
            let childName = ProcUtils.processName(pid: childPID).lowercased()
            if AIKind.detect(executable: childName) != nil {
                // Recurse with the AI as the new "top". Inside the
                // recursion we'll match the AI at depth 0 → idle, or
                // catch a tool descendant of it.
                return computeBusy(pid: childPID)
            }
        }

        // Plain pane: shell at prompt = idle, anything else = busy.
        let name = ProcUtils.processName(pid: pid).lowercased()
        return !Self.shellNames.contains(name)
    }

    /// Walk parent links from `pid` looking for an AI process. Returns
    /// the depth at which it was found (0 = `pid` itself), or nil if no
    /// AI is in the ancestry within the depth cap.
    private func aiAncestorDepth(from pid: Int32, maxDepth: Int = 16) -> Int? {
        var current = pid
        var depth = 0
        while depth < maxDepth, current > 1 {
            let name = ProcUtils.processName(pid: current).lowercased()
            if AIKind.detect(executable: name) != nil { return depth }
            guard let parent = ProcUtils.parentPID(of: current),
                  parent > 1, parent != current else { return nil }
            current = parent
            depth += 1
        }
        return nil
    }

    private func resolve(pids: [UUID: Int32], previousPids: [UUID: Int32]) {
        var kinds: [UUID: AIKind] = [:]
        var cwds: [UUID: String] = [:]
        var exited: Set<UUID> = []
        for (paneId, pid) in pids {
            let topName = ProcUtils.processName(pid: pid)
            if let kind = AIKind.detect(executable: topName) {
                kinds[paneId] = kind
                if let cwd = ProcUtils.processCwd(pid: pid) {
                    cwds[paneId] = cwd
                }
                continue
            }
            // L2 wrapper-child walk: codex installed via npm is `node` spawning
            // the real Rust binary as a child.
            var matchedViaChild = false
            for childPID in ProcUtils.childPIDs(of: pid) {
                let childName = ProcUtils.processName(pid: childPID)
                guard let kind = AIKind.detect(executable: childName) else { continue }
                kinds[paneId] = kind
                if let cwd = ProcUtils.processCwd(pid: childPID) {
                    cwds[paneId] = cwd
                }
                matchedViaChild = true
                break
            }
            if matchedViaChild { continue }
            // L3 argv scan: claude shipped as a Node shebang script under
            // nvm / fnm / volta runs in-process — proc_pidpath resolves to the
            // node binary and L1 misses, but argv carries the script path.
            if let kind = Self.aiKindFromArgs(pid: pid) {
                kinds[paneId] = kind
                if let cwd = ProcUtils.processCwd(pid: pid) {
                    cwds[paneId] = cwd
                }
                continue
            }
            // No AI detected this tick. If the foreground PID has changed
            // since the last scan AND there's no AI anywhere in the new
            // process tree, the AI genuinely exited (user typed `exit` in
            // claude). Without this, the kind stays stuck at the previous
            // value because applyScan's "preserve on miss" rule treats it
            // the same as a poller classification failure.
            if let prev = previousPids[paneId], prev != pid,
               aiAncestorDepth(from: pid) == nil {
                exited.insert(paneId)
            }
        }
        registry.applyScan(
            kinds: kinds, cwds: cwds,
            livePIDs: Set(pids.keys), exited: exited
        )
    }

    private static func aiKindFromArgs(pid: Int32) -> AIKind? {
        for arg in ProcUtils.processArgs(pid: pid) {
            let basename = (arg as NSString).lastPathComponent
            if let kind = AIKind.detect(executable: basename) {
                return kind
            }
        }
        return nil
    }
}
