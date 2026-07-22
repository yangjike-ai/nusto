// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// Quiet section label for one workspace in the sidebar (I4.1). Replaces
/// the old heavy workspace row: the workspace name is no longer a big
/// clickable row but a small uppercase label — non-clickable except for
/// the chevron toggle, double-click rename, and the right-click menu
/// (I4.2). Visual idiom mirrors `SidebarTabGroupHeader`.
///
/// Interactions:
/// - single click on the label: no-op (I4.2 — it's a label, not a button)
/// - double click on the label (0.45s cadence): inline rename
/// - chevron click: toggle collapse; wins over an in-flight rename
///   (rename cancels, spec edge-case table)
/// - right-click: rename / new browser pane / close workspace
struct WorkspaceSectionHeader: View {
    let workspace: Workspace
    let isCollapsed: Bool
    /// Precomputed by the caller via `showsAttentionBubble` — true iff the
    /// workspace is collapsed AND any pane inside has attention (I4.7).
    let hasAttention: Bool
    /// True iff this is the globally active workspace — the label tints
    /// cyan so the user can spot the current workspace at a glance.
    let isActive: Bool
    let reduceMotion: Bool
    let onToggleCollapse: () -> Void
    let onRename: (String) -> Void
    let onClose: () -> Void
    let onNewBrowserPane: () -> Void

    @StateObject private var renameVM: WorkspaceTabRenameVM
    @State private var lastTapAt: Date?

    /// Click cadence required to enter rename: a second click on the label
    /// within this many seconds switches it to edit mode. Same 0.45s rule
    /// the old WorkspaceTabRow used.
    private static let editGapWindow: TimeInterval = 0.45

    init(workspace: Workspace,
         isCollapsed: Bool,
         hasAttention: Bool,
         isActive: Bool = false,
         reduceMotion: Bool,
         onToggleCollapse: @escaping () -> Void,
         onRename: @escaping (String) -> Void,
         onClose: @escaping () -> Void = {},
         onNewBrowserPane: @escaping () -> Void = {}) {
        self.workspace = workspace
        self.isCollapsed = isCollapsed
        self.hasAttention = hasAttention
        self.isActive = isActive
        self.reduceMotion = reduceMotion
        self.onToggleCollapse = onToggleCollapse
        self.onRename = onRename
        self.onClose = onClose
        self.onNewBrowserPane = onNewBrowserPane
        _renameVM = StateObject(wrappedValue: WorkspaceTabRenameVM(initialName: workspace.name))
    }

    /// Uppercase mono label shown when the header is not in edit mode.
    static func displayLabel(for name: String) -> String {
        name.uppercased()
    }

    /// Attention bubbles up to the header only while collapsed — expanded
    /// workspaces surface their own dots on the pane chips inside the
    /// active block (I4.7). Same rule as `SidebarTabGroupHeader`.
    static func showsAttentionBubble(isCollapsed: Bool, childAttentionStates: [Bool]) -> Bool {
        SidebarTabGroupHeader.shouldBubble(collapsed: isCollapsed, childAttentionStates: childAttentionStates)
    }

    var body: some View {
        HStack(spacing: 7) {
            Button(action: {
                // Chevron prioritises collapse; an in-flight rename exits
                // with cancel, no commit (spec edge-case table).
                if renameVM.isEditing { renameVM.cancel() }
                onToggleCollapse()
            }) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(Palette.subtleText.opacity(0.6))
                    .frame(width: 12, height: 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            ZStack {
                if renameVM.isEditing {
                    TabRenameField(vm: renameVM, onCommit: { name in
                        onRename(name)
                    })
                    .transition(.opacity)
                } else {
                    Text(Self.displayLabel(for: workspace.name))
                        .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                        .tracking(1.4)
                        .foregroundColor(isActive
                            ? Palette.cyan
                            : Color(red: 110/255, green: 117/255, blue: 146/255))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .transition(.opacity)
                }
            }
            .animation(
                nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
                value: renameVM.isEditing
            )
            .onTapGesture { handleTap() }

            // Horizontal hairline filling remaining width (I4.1).
            Rectangle()
                .fill(Color.white.opacity(0.04))
                .frame(height: 1)

            // Attention bubble from collapsed children (I4.7).
            if hasAttention {
                Circle()
                    .fill(Color(red: 0.97, green: 0.46, blue: 0.55))
                    .frame(width: 5, height: 5)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.top, 8)
        .padding(.bottom, 3)
        .contentShape(Rectangle())
        .contextMenu {
            Button(String(localized: "sidebar.workspace.menu.rename")) {
                renameVM.startEditing(currentName: workspace.name)
            }
            Button(String(localized: "sidebar.workspace.menu.newBrowserPane")) {
                onNewBrowserPane()
            }
            Button(String(localized: "sidebar.workspace.menu.close"), role: .destructive) {
                onClose()
            }
        }
    }

    /// I4.2: a lone click on the label is a no-op (it only arms the
    /// cadence); the second click within the window enters rename.
    private func handleTap() {
        guard !renameVM.isEditing else { return }
        let now = Date()
        if let last = lastTapAt, now.timeIntervalSince(last) < Self.editGapWindow {
            renameVM.startEditing(currentName: workspace.name)
            lastTapAt = nil
        } else {
            lastTapAt = now
        }
    }
}
