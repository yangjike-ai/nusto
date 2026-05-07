// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import Combine

/// Branch health states surfaced through the footer chip color. dirty
/// trumps diverged when both apply (uncommitted work is the more
/// actionable signal). ahead-only or behind-only against upstream is
/// still considered clean — the working tree is consistent, the user
/// just needs to push or pull.
enum BranchState: Equatable {
    case clean
    case dirty
    case diverged
}

/// Lightweight git status fetcher used by the per-pane footer.
@MainActor
final class GitInfo: ObservableObject {
    struct Snapshot: Equatable {
        var branch: String?
        var isDirty: Bool
        var ahead: Int
        var behind: Int
        var hasUpstream: Bool
        var isRepo: Bool

        var state: BranchState {
            if isDirty { return .dirty }
            if hasUpstream && ahead > 0 && behind > 0 { return .diverged }
            return .clean
        }

        static let empty = Snapshot(
            branch: nil, isDirty: false, ahead: 0, behind: 0,
            hasUpstream: false, isRepo: false
        )

        /// Build a Snapshot from raw git command output.
        ///
        /// `branch`         — `git rev-parse --abbrev-ref HEAD`
        /// `porcelain`      — `git status --porcelain --untracked-files=no`
        /// `aheadBehindRaw` — `git rev-list --left-right --count @{u}...HEAD`
        ///                    format: `<behind>\t<ahead>` (left = upstream).
        ///                    nil when no upstream is configured.
        static func parse(
            branch: String?,
            porcelain: String?,
            aheadBehindRaw: String?
        ) -> Snapshot {
            guard let branchTrim = branch?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !branchTrim.isEmpty
            else {
                return .empty
            }
            let dirty = !(porcelain ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            var ahead = 0
            var behind = 0
            var hasUpstream = false
            if let raw = aheadBehindRaw?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                // git output: "<behind>\t<ahead>"
                let parts = raw.split(whereSeparator: { $0 == "\t" || $0 == " " })
                if parts.count >= 2,
                   let b = Int(parts[0]),
                   let a = Int(parts[1]) {
                    behind = b
                    ahead = a
                    hasUpstream = true
                }
            }
            return Snapshot(
                branch: branchTrim,
                isDirty: dirty,
                ahead: ahead,
                behind: behind,
                hasUpstream: hasUpstream,
                isRepo: true
            )
        }
    }

    @Published private(set) var snapshotByCwd: [String: Snapshot] = [:]

    private var refreshTimers: [String: Timer] = [:]
    private let refreshInterval: TimeInterval = 5

    /// Asks for a snapshot of the given cwd. First call kicks off an
    /// async git query and starts a periodic refresh. Subsequent calls
    /// return whatever's cached.
    func snapshot(for cwd: String) -> Snapshot {
        if refreshTimers[cwd] == nil { schedule(cwd: cwd) }
        return snapshotByCwd[cwd] ?? .empty
    }

    private func schedule(cwd: String) {
        refresh(cwd: cwd)
        let t = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh(cwd: cwd) }
        }
        refreshTimers[cwd] = t
    }

    private func refresh(cwd: String) {
        Task { [weak self] in
            let snap = await Self.runGit(cwd: cwd)
            guard let self else { return }
            await MainActor.run {
                if self.snapshotByCwd[cwd] != snap {
                    self.snapshotByCwd[cwd] = snap
                }
            }
        }
    }

    /// Resolve `<cwd>/.git` to its actual directory. Worktrees use a
    /// `.git` file containing a `gitdir: <path>` pointer. Returns nil
    /// for cwds that aren't repos at all.
    nonisolated static func resolveGitDir(forCwd cwd: String) -> URL? {
        let dotGit = URL(fileURLWithPath: cwd).appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir)
        else { return nil }
        if isDir.boolValue {
            return dotGit.standardizedFileURL
        }
        // .git is a file → worktree pointer
        guard let text = try? String(contentsOf: dotGit, encoding: .utf8) else { return nil }
        for raw in text.split(whereSeparator: { $0.isNewline }) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let prefix = "gitdir:"
            guard line.hasPrefix(prefix) else { continue }
            let rest = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            let resolved: URL = (rest as NSString).isAbsolutePath
                ? URL(fileURLWithPath: rest)
                : URL(fileURLWithPath: cwd).appendingPathComponent(rest)
            return resolved.standardizedFileURL
        }
        return nil
    }

    nonisolated private static func runGit(cwd: String) async -> Snapshot {
        async let branchTask        = git(["rev-parse", "--abbrev-ref", "HEAD"], cwd: cwd)
        async let porcelainTask     = git(["status", "--porcelain", "--untracked-files=no",
                                            "--no-optional-locks"], cwd: cwd)
        async let aheadBehindTask   = git(["rev-list", "--left-right", "--count",
                                            "@{u}...HEAD"], cwd: cwd)
        let branch       = await branchTask
        let porcelain    = await porcelainTask
        let aheadBehind  = await aheadBehindTask
        return Snapshot.parse(
            branch: branch,
            porcelain: porcelain,
            aheadBehindRaw: aheadBehind
        )
    }

    nonisolated private static func git(_ args: [String], cwd: String) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                p.arguments = args
                p.currentDirectoryURL = URL(fileURLWithPath: cwd)
                let stdout = Pipe()
                let stderr = Pipe()
                p.standardOutput = stdout
                p.standardError = stderr
                do { try p.run() } catch { cont.resume(returning: nil); return }
                p.waitUntilExit()
                guard p.terminationStatus == 0 else { cont.resume(returning: nil); return }
                let data = stdout.fileHandleForReading.readDataToEndOfFile()
                let s = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                cont.resume(returning: s)
            }
        }
    }
}
