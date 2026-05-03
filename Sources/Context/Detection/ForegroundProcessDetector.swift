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

import Darwin
import Foundation

enum AICliKind: String {
    case claude, codex, none

    static func detect(processName: String) -> AICliKind {
        let lower = processName.lowercased()
        if lower == "claude" { return .claude }
        if lower == "codex" { return .codex }
        return .none
    }
}

/// Process info row used by the walker. Decoupled from `kinfo_proc` so the
/// walker can be unit-tested with synthetic fixtures.
struct ProcInfo: Equatable {
    let pid: Int32
    let ppid: Int32
    let name: String
}

/// Detects whether any descendant process of nusto is `claude` or `codex`.
/// Process-wide, not per-pane: ghostty doesn't expose per-surface PTY fds
/// today, so we can't attribute an AI process back to a specific pane.
/// The drawer treats it as "an AI is running somewhere in nusto" — fine
/// for V1.
@MainActor
final class ForegroundProcessDetector: ObservableObject {
    private var cached: (kind: AICliKind, at: Date)?
    private let cacheLifetime: TimeInterval = 0.75

    private let processSource: () -> [ProcInfo]
    private let rootPID: Int32

    init() {
        self.processSource = ForegroundProcessDetector.liveSysctlSnapshot
        self.rootPID = getpid()
    }

    /// Test initialiser — inject the process snapshot and root pid.
    init(rootPID: Int32, processes: @escaping () -> [ProcInfo]) {
        self.processSource = processes
        self.rootPID = rootPID
    }

    /// Returns the AICliKind currently running anywhere in nusto's
    /// descendant process tree. `.claude` wins over `.codex` if both
    /// are present.
    func detect() -> AICliKind {
        if let cached, Date().timeIntervalSince(cached.at) < cacheLifetime {
            return cached.kind
        }
        let kind = computeUncached()
        cached = (kind, Date())
        return kind
    }

    /// Pure walker — exposed for testing.
    func computeUncached() -> AICliKind {
        let processes = processSource()
        var children: [Int32: [Int32]] = [:]
        var nameByPID: [Int32: String] = [:]
        for p in processes {
            children[p.ppid, default: []].append(p.pid)
            nameByPID[p.pid] = p.name
        }
        var sawClaude = false
        var sawCodex = false
        var stack: [Int32] = children[rootPID] ?? []
        while let pid = stack.popLast() {
            if let name = nameByPID[pid] {
                switch AICliKind.detect(processName: name) {
                case .claude: sawClaude = true
                case .codex: sawCodex = true
                case .none: break
                }
            }
            if let kids = children[pid] { stack.append(contentsOf: kids) }
        }
        if sawClaude { return .claude }
        if sawCodex { return .codex }
        return .none
    }

    // MARK: - Live sysctl snapshot

    /// Snapshot every running process via sysctl. Single syscall, ~few hundred
    /// entries on a workstation.
    private static func liveSysctlSnapshot() -> [ProcInfo] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        let probe = sysctl(&mib, 4, nil, &size, nil, 0)
        guard probe == 0, size > 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        let count = size / stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        let read = procs.withUnsafeMutableBytes { buf -> Int32 in
            var sz = buf.count
            return sysctl(&mib, 4, buf.baseAddress, &sz, nil, 0)
        }
        guard read == 0 else { return [] }
        return procs.compactMap { p in
            let pid = p.kp_proc.p_pid
            guard pid > 0 else { return nil }
            let ppid = p.kp_eproc.e_ppid
            let name: String = withUnsafeBytes(of: p.kp_proc.p_comm) { raw in
                let bytes = raw.bindMemory(to: CChar.self)
                guard let base = bytes.baseAddress else { return "" }
                return String(cString: base)
            }
            return ProcInfo(pid: pid, ppid: ppid, name: name)
        }
    }

    // MARK: - Legacy per-pane API (kept so existing call sites still compile)

    func foregroundProcess(forPaneId paneId: UUID,
                           ghosttyView: GhosttyTerminalView) -> (name: String, kind: AICliKind) {
        let kind = detect()
        let name: String
        switch kind {
        case .claude: name = "claude"
        case .codex: name = "codex"
        case .none: name = "zsh"
        }
        return (name, kind)
    }
}

extension GhosttyTerminalView {
    /// Per-pane process name is unavailable today — see ForegroundProcessDetector.
    func foregroundProcessName() -> String? { nil }
}
