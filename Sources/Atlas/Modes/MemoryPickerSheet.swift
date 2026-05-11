// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import AppKit
import SwiftUI

/// Sheet-style memory picker invoked by ⌘⇧I. Lets the user search the memory
/// store and insert a reference into the focused terminal pane via a single
/// `TerminalSurface.sendText` call.
///
/// This complements `MemoryInlinePicker`: the inline trigger (typing
/// `@memory `) requires reading from the ghostty surface, which the C API
/// doesn't expose. The shortcut path is deterministic and works today.
struct MemoryPickerSheet: View {
    @ObservedObject var store: MemoryStore
    let onPick: (MemoryNode) -> Void
    let onCancel: () -> Void

    @State private var query: String = ""
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("@")
                    .foregroundColor(Palette.cyan)
                    .font(Typography.body)
                TextField(String(localized: "atlas.memoryPicker.placeholder"), text: $query)
                    .textFieldStyle(.plain)
                    .focused($inputFocused)
                    .onSubmit {
                        if let first = MemoryPaletteRouter.search(query: query, in: store).first {
                            onPick(first.node)
                        }
                    }
                Spacer()
                Text("ESC").foregroundColor(Palette.subtleText).font(Typography.tag)
            }
            .padding(12)
            .background(Color.white.opacity(0.02))

            Divider().background(Color.white.opacity(0.06))

            ScrollView {
                let hits = MemoryPaletteRouter.search(query: query, in: store).prefix(8)
                if hits.isEmpty {
                    Text(query.isEmpty
                         ? String(localized: "atlas.memoryPicker.emptyHint")
                         : String(format: String(localized: "atlas.memoryPicker.noMatch"), query))
                        .foregroundColor(Palette.subtleText)
                        .padding(20)
                } else {
                    ForEach(Array(hits)) { hit in
                        Button {
                            onPick(hit.node)
                        } label: {
                            HStack {
                                LetterformTag(hit.node.source.label.uppercased(),
                                               color: hit.node.source.color, style: .chip)
                                Text(hit.node.displayName)
                                    .foregroundColor(Palette.foreground)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer()
                                Text(String(format: String(localized: "palette.memory.hits"), hit.node.hitCount))
                                    .font(Typography.tag)
                                    .foregroundColor(Palette.subtleText)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 320)
        }
        .frame(width: 560)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Palette.background.opacity(0.98))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Palette.cyan.opacity(0.30), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.5), radius: 32, x: 0, y: 8)
        .onAppear { inputFocused = true }
        .onExitCommand { onCancel() }
    }
}

/// Shared helper: insert a memory reference into whichever terminal pane is
/// currently first responder. Used by both the shortcut sheet and any future
/// inline trigger. The string format is `@memory:<displayName>` — short, easy
/// to spot in shell history, and parsable by future server-side tooling.
@MainActor
enum MemoryInjector {
    static func insert(_ node: MemoryNode) {
        let snippet = "@memory:\(node.displayName) "
        // Find the focused terminal view in the active key window.
        if let term = NSApp.keyWindow?.firstResponder as? GhosttyTerminalView {
            term.injectText(snippet)
            return
        }
        // Fallback: copy to clipboard so the user can paste manually.
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippet, forType: .string)
    }
}
