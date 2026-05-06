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
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        return TerminalProcess(executable: shell, args: ["-l"])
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
