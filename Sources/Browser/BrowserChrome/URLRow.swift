// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Inline-editable URL row. Read-only display by default; click flips
/// into an editable TextField. Enter loads, Escape cancels.
///
/// The placeholder `https://...` doubles as the discoverability hint
/// when the URL is empty — a leading globe icon would be redundant.
struct URLRow: View {
    let url: String
    let onSubmit: (String) -> Void

    @State private var editing = false
    @State private var editText = ""
    @FocusState private var fieldFocused: Bool

    @State private var hovering = false

    var body: some View {
        Group {
            if editing {
                editingField
            } else {
                displayLabel
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(backgroundFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(strokeColor, lineWidth: 1)
        )
        .onHover { hovering = $0 }
    }

    @ViewBuilder
    private var displayLabel: some View {
        Text(displayString)
            .font(.system(size: 11, design: .monospaced))
            .foregroundColor(url.isEmpty ? Color(white: 0.45) : Color(red: 185/255, green: 188/255, blue: 193/255))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { beginEditing() }
    }

    @ViewBuilder
    private var editingField: some View {
        TextField("https://...", text: $editText)
            .textFieldStyle(.plain)
            .font(.system(size: 11, design: .monospaced))
            .foregroundColor(.white)
            .focused($fieldFocused)
            .onSubmit {
                onSubmit(Self.normalize(editText))
                editing = false
            }
            .onExitCommand {
                editing = false
            }
            .onAppear { fieldFocused = true }
    }

    private var backgroundFill: Color {
        if editing { return Color.black.opacity(0.35) }
        if hovering { return Color.white.opacity(0.05) }
        return Color.black.opacity(0.20)
    }

    private var strokeColor: Color {
        if editing {
            return Color(red: 160/255, green: 140/255, blue: 255/255).opacity(0.55)
        }
        if hovering {
            return Color.white.opacity(0.15)
        }
        return Color.white.opacity(0.08)
    }

    private func beginEditing() {
        editText = url
        editing = true
    }

    private var displayString: String {
        if url.isEmpty { return "https://..." }
        guard let parsed = URL(string: url), let host = parsed.host else {
            return url
        }
        return host + (parsed.path.isEmpty ? "" : parsed.path)
    }

    /// Trim whitespace; if non-empty and missing a scheme, prepend
    /// `https://`. Empty input passes through as empty so the caller
    /// can decide whether to navigate.
    static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.isEmpty && !s.contains("://") {
            s = "https://" + s
        }
        return s
    }
}
