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

/// The frozen-pane-after-process-exited overlay's data. Pure, no AppKit
/// dependency, so it's testable from XCTest.
///
/// `exitCode` follows libghostty's `ghostty_surface_message_childexited_s`
/// shape: it's the OS exit status as the kernel reports it. POSIX shells
/// encode signal-killed processes as 128 + signal number, hence the
/// well-known 130 (SIGINT), 137 (SIGKILL), 143 (SIGTERM) friendlier copy.
struct PaneExitState: Equatable {
    let exitCode: UInt32
    let runtimeMs: UInt64
    let finishedAt: Date

    var isFailure: Bool { exitCode != 0 }

    /// Compact label rendered in the bar. POSIX-style 128 + signal codes
    /// get a friendlier suffix; everything else just shows the raw code.
    var codeText: String {
        switch exitCode {
        case 130: return "code 130 · interrupted"
        case 137: return "code 137 · killed"
        case 143: return "code 143 · terminated"
        default:  return "code \(exitCode)"
        }
    }
}
