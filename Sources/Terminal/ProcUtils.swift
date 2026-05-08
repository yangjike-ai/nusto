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

    /// Parent PID via `proc_pidinfo(... PROC_PIDTBSDINFO ...)`. Returns
    /// nil for PID 1 / launchd / inaccessible processes. Used by the AI
    /// poller to walk up from a PTY's foreground PID looking for an AI
    /// ancestor — required for "claude is shelling out to bash" busy
    /// detection, since the bash subprocess (not claude) is what
    /// `tcgetpgrp` sees during a tool call.
    static func parentPID(of pid: Int32) -> Int32? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let ret = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard ret == size else { return nil }
        let p = Int32(bitPattern: info.pbi_ppid)
        return p > 0 ? p : nil
    }

    /// Direct children of `pid` (one level only). Used by the AI poller's
    /// fallback path — when a pane's foreground process is `node`/`bun`/etc.
    /// (a wrapper script that spawned the real AI binary), we walk one
    /// level of children to find e.g. the actual `codex` binary.
    ///
    /// `proc_listpids(PROC_PPID_ONLY, pid, ...)` is documented in
    /// `<libproc.h>`; it returns the byte count of pids written, or 0
    /// if the parent has no children or the syscall failed.
    static func childPIDs(of pid: Int32) -> [Int32] {
        guard pid >= 0 else { return [] }
        // Probe — pass nil/0 to ask for the total byte count.
        let probe = proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(pid), nil, 0)
        guard probe > 0 else { return [] }
        let stride = MemoryLayout<Int32>.stride
        let cap = Int(probe) / stride + 8 // +8 slack so concurrent fork doesn't truncate
        var buf = [Int32](repeating: 0, count: cap)
        let bufCount = buf.count
        let written = buf.withUnsafeMutableBufferPointer { ptr -> Int32 in
            proc_listpids(
                UInt32(PROC_PPID_ONLY),
                UInt32(pid),
                ptr.baseAddress,
                Int32(bufCount * stride)
            )
        }
        guard written > 0 else { return [] }
        let n = max(0, Int(written) / stride)
        return Array(buf.prefix(n)).filter { $0 > 0 }
    }

    /// Decodes the wire format produced by `sysctl(KERN_PROCARGS2)`:
    ///
    ///     [Int32 argc][argv0 \0][argv1 \0]...[argvN-1 \0][...env...]
    ///
    /// Returns up to `argc` argv strings. Robust to truncation (returns what
    /// exists), malformed input (returns empty), and trailing env data
    /// (stops at argc strings). Pure function so tests can drive it without
    /// a live PID.
    static func decodeProcArgs(_ data: Data) -> [String] {
        let argcSize = MemoryLayout<Int32>.size
        guard data.count >= argcSize else { return [] }
        let argc: Int32 = data.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: 0, as: Int32.self)
        }
        guard argc > 0 else { return [] }
        var out: [String] = []
        var cursor = argcSize
        while out.count < Int(argc), cursor < data.count {
            var end = cursor
            while end < data.count, data[end] != 0 { end += 1 }
            if end == cursor {
                // Empty token (kernel padding between sections). Skip and
                // keep scanning, but don't count it against argc.
                cursor = end + 1
                continue
            }
            let bytes = data.subdata(in: cursor..<end)
            if let s = String(data: bytes, encoding: .utf8) {
                out.append(s)
            }
            cursor = end + 1
        }
        return out
    }

    /// Full argv of `pid` via `sysctl(KERN_PROCARGS2)`. Returns an empty
    /// array on failure (process exited, EPERM, malformed buffer). The
    /// AI poller's L3 fallback runs `AIKind.detect` on each arg's basename
    /// to catch in-process Node CLIs (`claude` shipped as a Node shebang
    /// script via nvm / fnm / volta, where `proc_pidpath` resolves to the
    /// node binary and L1's basename match misses).
    static func processArgs(pid: Int32) -> [String] {
        guard pid > 0 else { return [] }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        // Probe size.
        var size = 0
        if sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) != 0 || size == 0 {
            return []
        }
        var buf = [UInt8](repeating: 0, count: size)
        let ret = buf.withUnsafeMutableBufferPointer { ptr -> Int32 in
            sysctl(&mib, UInt32(mib.count), ptr.baseAddress, &size, nil, 0)
        }
        guard ret == 0 else { return [] }
        return decodeProcArgs(Data(buf.prefix(size)))
    }
}
