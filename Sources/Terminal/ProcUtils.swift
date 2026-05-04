// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import Darwin

/// Per-PID lookups via libproc. Used by the AI poller to translate a PTY's
/// foreground PID into a process name (claude, codex, zsh, …) and a working
/// directory (so the sidebar subtitle can show "~/work/nusto" without us
/// tracking pane cwds separately).
enum ProcUtils {
    /// Process executable basename for a PID. Empty string when libproc
    /// rejects the PID (process exited or insufficient permissions).
    /// Buffer is `4 * MAXPATHLEN` (PROC_PIDPATHINFO_MAXSIZE) — Apple's
    /// header marks the macro unavailable to Swift, so the literal is
    /// inlined here.
    static func processName(pid: Int32) -> String {
        var pathBuf = [CChar](repeating: 0, count: 4 * 1024)
        let ret = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
        guard ret > 0 else { return "" }
        let path = String(cString: pathBuf)
        return (path as NSString).lastPathComponent
    }

    /// Working directory of a PID. Walks `proc_pidinfo` with PROC_PIDVNODEPATHINFO
    /// — same syscall macOS uses for `lsof -p`.
    static func processCwd(pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        let ret = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size)
        guard ret == size else { return nil }
        // pvi_cdir.vip_path is a fixed-size CChar array — read until NUL.
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { buf in
            guard let base = buf.baseAddress else { return nil as String? }
            let cstr = base.assumingMemoryBound(to: CChar.self)
            let s = String(cString: cstr)
            return s.isEmpty ? nil : s
        }
    }
}
