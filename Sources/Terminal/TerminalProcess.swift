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

import Foundation

/// Lightweight PTY launcher that spawns a child process whose stdin/stdout/stderr
/// are routed into a libghostty surface. Mostly a thin wrapper that delegates
/// the heavy lifting to GhosttyTerminalView's surface APIs.
final class TerminalProcess {
    let executable: String
    let args: [String]
    let cwd: URL?
    let env: [String: String]

    init(executable: String, args: [String] = [], cwd: URL? = nil, env: [String: String] = [:]) {
        self.executable = executable
        self.args = args
        self.cwd = cwd
        self.env = env
    }

    /// Default shell process for a fresh terminal pane.
    static var defaultShell: TerminalProcess {
        return shell(startingAt: nil as String?)
    }

    /// Default shell with an optional starting working directory. Used by
    /// the pane restore path so a pane that was last in `~/work/foo` on
    /// the previous launch reopens there. A non-existent path silently
    /// falls back to the user's home directory (the OS's default when
    /// `cwd` is nil).
    ///
    /// `paneId` is mixed into the env (`NUSTO_TERMINAL_ID` / optional
    /// `NUSTO_AGENT_SESSION_ID`) so the bundled `nusto-mcp` binary
    /// running inside the shell can route MCP calls back to the right
    /// pane. Pass `nil` (or omit) to skip env injection — useful for
    /// tests that don't care about the MCP wiring.
    static func shell(
        startingAt cwd: String?,
        paneId: UUID? = nil,
        agentSessionDetected: Bool = false
    ) -> TerminalProcess {
        let shellPath = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let cwdURL: URL? = cwd.flatMap { path in
            let url = URL(fileURLWithPath: path)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        var env: [String: String] = [:]
        if let paneId {
            // No socket server runs while the browser pane feature is
            // gated off, so don't point shells at one.
            if FeatureFlags.browserPane {
                env["NUSTO_BROWSER_SOCKET"] = BrowserSocketServer.defaultSocketURL().path
            }
            env["NUSTO_TERMINAL_ID"] = paneId.uuidString
            // v1: pane id == agent session id. The shell only sees this
            // env var when the AI was already detected at spawn time;
            // late detections flow through the sidecar file (see
            // `AppModel.startBrowserMCP`) instead of a live env update.
            if agentSessionDetected {
                env["NUSTO_AGENT_SESSION_ID"] = paneId.uuidString
            }
        }
        return TerminalProcess(executable: shellPath, args: ["-l"], cwd: cwdURL, env: env)
    }
}

extension TerminalProcess {
    static func claude(prompt: String) -> TerminalProcess {
        return TerminalProcess(
            executable: "/usr/local/bin/claude",
            args: ["--output-format=stream-json", prompt]
        )
    }
}
