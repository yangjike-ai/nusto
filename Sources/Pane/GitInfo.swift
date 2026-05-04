// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import Combine

/// Lightweight git status fetcher used by the per-pane footer. Resolves
/// `branch` + `isDirty` for a working directory by shelling out to
/// `/usr/bin/git`. Results are cached per cwd; a per-pane refresh interval
/// (5 s) keeps things current without hammering git on every redraw.
@MainActor
final class GitInfo: ObservableObject {
    struct Snapshot: Equatable {
        var branch: String?
        var isDirty: Bool
        var isRepo: Bool
    }

    @Published private(set) var snapshotByCwd: [String: Snapshot] = [:]

    private var refreshTimers: [String: Timer] = [:]
    private let refreshInterval: TimeInterval = 5

    /// Asks for a snapshot of the given cwd. First call kicks off an
    /// async git query and starts a periodic refresh. Subsequent calls
    /// return whatever's cached.
    func snapshot(for cwd: String) -> Snapshot {
        if refreshTimers[cwd] == nil { schedule(cwd: cwd) }
        return snapshotByCwd[cwd] ?? Snapshot(branch: nil, isDirty: false, isRepo: false)
    }

    private func schedule(cwd: String) {
        refresh(cwd: cwd)
        let t = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh(cwd: cwd) }
        }
        refreshTimers[cwd] = t
    }

    private func refresh(cwd: String) {
        Task {
            // Run the git CLI off-main, then hop back to MainActor (Task
            // inherits this context) to apply the result.
            let snap = await Task.detached { Self.runGit(cwd: cwd) }.value
            if snapshotByCwd[cwd] != snap {
                snapshotByCwd[cwd] = snap
            }
        }
    }

    /// Spawn `/usr/bin/git` once for branch + dirty. Two queries in one
    /// process invocation would be slightly cheaper but harder to read;
    /// this is fine at 5 s cadence. `nonisolated` so the detached task
    /// can call it without crossing the MainActor boundary.
    nonisolated private static func runGit(cwd: String) -> Snapshot {
        let branch = git(["rev-parse", "--abbrev-ref", "HEAD"], cwd: cwd)
        guard let branch, !branch.isEmpty, branch != "HEAD" else {
            // Outside a repo, or detached. Treat as non-repo for the UI.
            return Snapshot(branch: branch, isDirty: false, isRepo: branch != nil)
        }
        let dirty = git(["status", "--porcelain"], cwd: cwd) ?? ""
        return Snapshot(
            branch: branch,
            isDirty: !dirty.isEmpty,
            isRepo: true
        )
    }

    nonisolated private static func git(_ args: [String], cwd: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        let stdout = Pipe()
        let stderr = Pipe()
        p.standardOutput = stdout
        p.standardError = stderr
        do {
            try p.run()
        } catch {
            return nil
        }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
