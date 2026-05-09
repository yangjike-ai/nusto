// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import Combine
import CoreServices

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

/// Process-wide coordinator that fans `setAppActive` out to every live
/// `GitInfo` instance. Each pane owns its own GitInfo (via @StateObject
/// on PaneFooterBar), so a singleton broker is the simplest way to route
/// lifecycle without threading an AppModel reference into every footer.
@MainActor
final class GitInfoCoordinator {
    static let shared = GitInfoCoordinator()
    private struct WeakBox { weak var ref: GitInfo? }
    private var instances: [WeakBox] = []

    func register(_ g: GitInfo) {
        instances.append(WeakBox(ref: g))
        instances.removeAll { $0.ref == nil }
    }

    func setAppActive(_ active: Bool) {
        instances.removeAll { $0.ref == nil }
        for box in instances { box.ref?.setAppActive(active) }
    }
}

/// Lightweight git status fetcher used by the per-pane footer.
/// FSEvents-driven primary path with a 60s safety timer backup; the
/// safety timer pauses while the app is backgrounded.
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

    private struct CwdWatcher {
        var fsStream: FSEventStreamRef?
        var safetyTimer: Timer?
        var debounceTask: Task<Void, Never>?
        var lastRefresh: Date = .distantPast
    }

    private var watchersByCwd: [String: CwdWatcher] = [:]
    private var isAppActive: Bool = true
    private let safetyInterval: TimeInterval = 60

    init() {
        Task { @MainActor in
            GitInfoCoordinator.shared.register(self)
        }
    }

    deinit {
        // GitInfo is created via @StateObject on PaneFooterBar, so it's
        // bound to the main actor and reaches deinit from there.
        // assumeIsolated lets us tear down FSEvent streams + the safety
        // timer without crossing actor boundaries the strict-concurrency
        // checker would otherwise flag.
        MainActor.assumeIsolated {
            for w in watchersByCwd.values {
                if let s = w.fsStream {
                    FSEventStreamStop(s)
                    FSEventStreamInvalidate(s)
                    FSEventStreamRelease(s)
                }
                w.safetyTimer?.invalidate()
            }
        }
    }

    /// Asks for a snapshot of the given cwd. First call registers an
    /// FSEvents watcher on the cwd's git dir + a 60s safety timer, and
    /// kicks off an immediate refresh.
    func snapshot(for cwd: String) -> Snapshot {
        if watchersByCwd[cwd] == nil { startWatching(cwd: cwd) }
        return snapshotByCwd[cwd] ?? .empty
    }

    /// Tell GitInfo whether the app is in the foreground. While
    /// inactive, the safety timer is paused (FSEvents subscriptions
    /// stay live — kernel-driven, free when idle). On reactivate, all
    /// known cwds get an immediate refresh — that's exactly the moment
    /// the user is about to glance at the chip.
    func setAppActive(_ active: Bool) {
        guard isAppActive != active else { return }
        isAppActive = active
        if active {
            for cwd in watchersByCwd.keys {
                refresh(cwd: cwd)
                resumeSafetyTimer(cwd: cwd)
            }
        } else {
            for (cwd, var w) in watchersByCwd {
                w.safetyTimer?.invalidate()
                w.safetyTimer = nil
                watchersByCwd[cwd] = w
            }
        }
    }

    /// Box stored as `FSEventStreamContext.info` — holds enough state
    /// for the C callback to dispatch back to the actor without capturing
    /// actor-isolated values in a function-pointer closure.
    private final class FSEventBox: @unchecked Sendable {
        weak var gitInfo: GitInfo?
        let cwd: String
        init(gitInfo: GitInfo, cwd: String) {
            self.gitInfo = gitInfo
            self.cwd = cwd
        }
    }

    private func startWatching(cwd: String) {
        var watcher = CwdWatcher()
        watchersByCwd[cwd] = watcher
        refresh(cwd: cwd)

        guard let gitDir = Self.resolveGitDir(forCwd: cwd) else {
            // Not a repo — keep the entry so we don't re-attempt on
            // every snapshot read.
            return
        }
        let paths = [gitDir.path] as CFArray
        let box = FSEventBox(gitInfo: self, cwd: cwd)
        var ctx = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(box).toOpaque(),
            retain: nil,
            release: { ptr in
                guard let ptr else { return }
                Unmanaged<GitInfo.FSEventBox>.fromOpaque(ptr).release()
            },
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, _, _ in
            guard let info else { return }
            let b = Unmanaged<GitInfo.FSEventBox>.fromOpaque(info).takeUnretainedValue()
            guard let pathArr = unsafeBitCast(rawPaths, to: CFArray.self) as? [String] else { return }
            let n = min(Int(count), pathArr.count)
            let touched = Array(pathArr.prefix(n))
            let capturedCwd = b.cwd
            Task { @MainActor [weak b] in
                b?.gitInfo?.onFSEvents(cwd: capturedCwd, paths: touched)
            }
        }
        let flags: UInt32 = UInt32(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagUseCFTypes
        )
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &ctx,
            paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.05, flags
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        watcher.fsStream = stream
        watchersByCwd[cwd] = watcher

        if isAppActive { resumeSafetyTimer(cwd: cwd) }
    }

    private func resumeSafetyTimer(cwd: String) {
        guard var w = watchersByCwd[cwd] else { return }
        w.safetyTimer?.invalidate()
        w.safetyTimer = Timer.scheduledTimer(withTimeInterval: safetyInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      let last = self.watchersByCwd[cwd]?.lastRefresh
                else { return }
                if Date().timeIntervalSince(last) >= self.safetyInterval - 0.5 {
                    self.refresh(cwd: cwd)
                }
            }
        }
        watchersByCwd[cwd] = w
    }

    private func onFSEvents(cwd: String, paths: [String]) {
        let interestingNames: Set<String> = [
            "HEAD", "index", "packed-refs",
            "MERGE_HEAD", "REBASE_HEAD", "CHERRY_PICK_HEAD", "FETCH_HEAD",
            "ORIG_HEAD"
        ]
        let interesting = paths.contains { p in
            let leaf = (p as NSString).lastPathComponent
            if interestingNames.contains(leaf) { return true }
            return p.contains("/refs/heads/") || p.contains("/refs/remotes/")
        }
        guard interesting else { return }
        guard var w = watchersByCwd[cwd] else { return }
        w.debounceTask?.cancel()
        w.debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            self?.refresh(cwd: cwd)
        }
        watchersByCwd[cwd] = w
    }

    private func refresh(cwd: String) {
        Task { [weak self] in
            let snap = await Self.runGit(cwd: cwd)
            guard let self else { return }
            await MainActor.run {
                if self.snapshotByCwd[cwd] != snap {
                    self.snapshotByCwd[cwd] = snap
                }
                if var w = self.watchersByCwd[cwd] {
                    w.lastRefresh = Date()
                    self.watchersByCwd[cwd] = w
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
