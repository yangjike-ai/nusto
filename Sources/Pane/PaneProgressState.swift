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

/// State for the per-pane OSC 9;4 progress line. Pure, no AppKit.
///
/// `fraction` is in 0...1 — clamped at apply() time so callers can
/// pass raw 0–100 percentages from libghostty without bounds-checking.
struct PaneProgressState: Equatable {
    enum Kind: Equatable { case idle, running, indeterminate, error }
    var kind: Kind
    var fraction: Double

    static let idle = PaneProgressState(kind: .idle, fraction: 0)

    enum Input: Equatable {
        case setProgress
        case removed
        case errored
        case indeterminate
    }

    mutating func apply(state: Input, percent: UInt8) {
        switch state {
        case .setProgress:
            kind = .running
            fraction = Double(min(percent, 100)) / 100.0
        case .removed:
            kind = .idle
            fraction = 0
        case .errored:
            kind = .error
            fraction = Double(min(percent, 100)) / 100.0
        case .indeterminate:
            kind = .indeterminate
            fraction = 0
        }
    }
}
