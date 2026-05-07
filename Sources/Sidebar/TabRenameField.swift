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

@MainActor
final class WorkspaceTabRenameVM: ObservableObject {
    @Published var draft: String
    @Published var isEditing: Bool = false
    /// The last committed name. Tracks across edits so the cancel target
    /// follows the workspace's current name. Was a `let` set at
    /// construction time, which left a renamed workspace's edit field
    /// pre-populated with its long-stale "Workspace N" original.
    private(set) var committedName: String

    init(initialName: String) {
        self.committedName = initialName
        self.draft = initialName
    }

    func startEditing(currentName: String) {
        committedName = currentName
        draft = currentName
        isEditing = true
    }

    @discardableResult
    func commit() -> String? {
        defer { isEditing = false }
        do {
            try Workspace.validateName(draft)
            let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            committedName = trimmed
            return trimmed
        } catch {
            draft = committedName
            return nil
        }
    }

    func cancel() {
        draft = committedName
        isEditing = false
    }
}

struct TabRenameField: View {
    @ObservedObject var vm: WorkspaceTabRenameVM
    let onCommit: (String) -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("", text: $vm.draft)
            .focused($isFocused)
            .textFieldStyle(.plain)
            .font(Typography.tabTitle)
            .foregroundColor(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.black.opacity(0.45))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Palette.cyan.opacity(0.55), lineWidth: 1)
                    )
            )
            .onAppear { isFocused = true }
            .onSubmit {
                if let name = vm.commit() { onCommit(name) }
            }
            .onExitCommand { vm.cancel() }
            .onChange(of: isFocused) { focused in
                // Clicking outside / window losing key focus → commit and exit.
                guard !focused, vm.isEditing else { return }
                if let name = vm.commit() { onCommit(name) }
            }
    }
}
