// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// Sidebar row representing one `WorkspaceTab` inside a workspace.
/// Rendered between the workspace's header row and the pane sub-rows
/// of the active tab. Hidden when the workspace has only a single
/// ungrouped tab (legacy UX — see SidebarShell's rendering loop).
struct SidebarTabRow: View {
    let workspaceId: UUID
    let tab: WorkspaceTab
    let isActive: Bool
    let hasAttention: Bool
    let onActivate: () -> Void
    let onClose: () -> Void
    let onRename: (String) -> Void

    @StateObject private var renameVM: WorkspaceTabRenameVM
    @State private var hovering = false
    @State private var lastTapAt: Date?

    private static let editGapWindow: TimeInterval = 0.45

    init(workspaceId: UUID, tab: WorkspaceTab, isActive: Bool, hasAttention: Bool,
         onActivate: @escaping () -> Void, onClose: @escaping () -> Void,
         onRename: @escaping (String) -> Void) {
        self.workspaceId = workspaceId
        self.tab = tab
        self.isActive = isActive
        self.hasAttention = hasAttention
        self.onActivate = onActivate
        self.onClose = onClose
        self.onRename = onRename
        _renameVM = StateObject(wrappedValue: WorkspaceTabRenameVM(initialName: tab.name))
    }

    var body: some View {
        HStack(spacing: 7) {
            // Attention dot — 5pt salmon, matches PaneSubItemRow.attentionDot color
            if hasAttention {
                Circle()
                    .fill(Color(red: 1.0, green: 0.32, blue: 0.32))
                    .frame(width: 5, height: 5)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.45), lineWidth: 0.5))
            }
            ZStack {
                if renameVM.isEditing {
                    TabRenameField(vm: renameVM, onCommit: { newName in
                        onRename(newName)
                    })
                } else {
                    Text(tab.name)
                        .font(.system(size: 11))
                        .foregroundColor(isActive ? Color.white : Color(white: 0.55))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
            if hovering, !renameVM.isEditing {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(Color(white: 0.45))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, 22)
        .padding(.trailing, 10)
        .padding(.vertical, 3)
        .background(
            isActive
                ? Color(red: 0.49, green: 0.81, blue: 1.0).opacity(0.04)
                : Color.clear
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            let now = Date()
            if isActive, let last = lastTapAt, now.timeIntervalSince(last) < Self.editGapWindow {
                renameVM.startEditing(currentName: tab.name)
                lastTapAt = nil
            } else {
                // Only arm rename trigger when clicking a tab that's ALREADY active.
                // A first click on an inactive tab just selects; the second click
                // on the now-active tab (within the window) won't trigger rename
                // because lastTapAt is nil.
                if isActive {
                    lastTapAt = now
                } else {
                    lastTapAt = nil
                }
                onActivate()
            }
        }
        .contextMenu {
            Button(String(localized: "sidebar.workspace.menu.rename")) {
                renameVM.startEditing(currentName: tab.name)
            }
        }
    }
}
