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

/// Frosted popover with a single editable URL field. Autofocuses on
/// appear, submits on enter, dismisses on escape.
///
/// `normalize` is `static` so it can be unit-tested without spinning
/// up the SwiftUI environment.
struct URLEditPopover: View {
    let initial: String
    let onSubmit: (String) -> Void

    @State private var text: String = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            TextField("https://...", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: .monospaced))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(minWidth: 360)
                .focused($focused)
                .onSubmit {
                    onSubmit(Self.normalize(text))
                }
                .onAppear {
                    text = initial
                    focused = true
                }
                .onExitCommand {
                    onSubmit(initial)
                }
        }
        .background(.ultraThinMaterial)
    }

    /// Trims whitespace; if the result is non-empty and lacks a scheme,
    /// prepend `https://`. Empty input passes through as empty so the
    /// caller can decide whether to navigate at all.
    static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.isEmpty && !s.contains("://") {
            s = "https://" + s
        }
        return s
    }
}
