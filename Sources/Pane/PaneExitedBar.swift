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

import SwiftUI

/// Top-of-pane overlay shown after the child PTY process exits.
/// Sci-fi-restrained design: 28px tall, baseline 11px monospace,
/// exit 0 → slate; non-zero → red palette; RESTART (cyan) and CLOSE
/// (dim) on the right.
struct PaneExitedBar: View {
    let state: PaneExitState
    let onRestart: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            statusDot.frame(width: 5, height: 5)
            Text(String(localized: "pane.exited.title"))
                .tracking(1.0)
                .foregroundStyle(state.isFailure ? failedLabel : neutralLabel)
            Text(state.codeText)
                .foregroundStyle(state.isFailure ? failedLabel : Color.secondary)

            Spacer()

            Button(String(localized: "pane.exited.restart"), action: onRestart)
                .buttonStyle(.plain)
                .tracking(0.6)
                .foregroundStyle(cyanAccent)
            Button(String(localized: "pane.exited.close"), action: onClose)
                .buttonStyle(.plain)
                .tracking(0.6)
                .foregroundStyle(Color.secondary)
        }
        .font(.system(size: 11, design: .monospaced))
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(barBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 1)
        }
    }

    private var statusDot: some View {
        Circle()
            .fill(state.isFailure ? Color(red: 0.94, green: 0.27, blue: 0.27)
                                  : Color.secondary)
    }

    private var failedLabel: Color { Color(red: 0.99, green: 0.65, blue: 0.65) }
    private var neutralLabel: Color { Color.secondary.opacity(0.85) }
    private var cyanAccent: Color { Color(red: 0.13, green: 0.83, blue: 0.93) }

    private var barBackground: some View {
        LinearGradient(
            colors: state.isFailure
                ? [Color(red: 0.11, green: 0.05, blue: 0.07),
                   Color(red: 0.04, green: 0.07, blue: 0.13)]
                : [Color(red: 0.06, green: 0.09, blue: 0.16),
                   Color(red: 0.04, green: 0.07, blue: 0.13)],
            startPoint: .top, endPoint: .bottom
        )
    }
}
