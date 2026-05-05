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

/// Sci-fi-restrained toggle pill replacing the system `Toggle`.
/// 26×14 track with a 10pt knob. Cyan when on, slate when off.
/// The animation curve matches `.nustoBar` so it composes with our
/// other bar transitions.
struct NustoToggle: View {
    @Binding var isOn: Bool
    var disabled: Bool = false
    var label: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            track
            if let label {
                Text(label)
                    .font(Typography.body)
                    .foregroundColor(disabled ? Palette.subtleText : Palette.foreground)
            }
        }
        .opacity(disabled ? 0.45 : 1.0)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !disabled else { return }
            isOn.toggle()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? "On" : "Off")
    }

    private var track: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            RoundedRectangle(cornerRadius: 7)
                .fill(isOn ? Palette.cyan.opacity(0.18) : Palette.subtleText.opacity(0.18))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(isOn ? Palette.cyan : Palette.subtleText.opacity(0.55),
                                lineWidth: 1)
                )

            Circle()
                .fill(isOn ? Palette.cyan : Palette.subtleText)
                .frame(width: 10, height: 10)
                .padding(.horizontal, 2)
        }
        .frame(width: 26, height: 14)
        .animation(.nustoBar, value: isOn)
    }
}
