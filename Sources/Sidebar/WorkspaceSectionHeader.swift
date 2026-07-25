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
    /// Precomputed by the caller via `showsBusyIndicator` — true iff the
    /// workspace is collapsed AND any AI pane inside is busy. Mirrors the
    /// attention bubble's "bubble up only while collapsed" rule: expanded
    /// workspaces surface busy state on the pane rows themselves.
    let hasBusy: Bool
    /// True iff this is the globally active workspace — the label tints
    /// cyan so the user can spot the current workspace at a glance.
    let isActive: Bool
    let reduceMotion: Bool
    let onToggleCollapse: () -> Void
    let onRename: (String) -> Void
    let onClose: () -> Void
    let onNewBrowserPane: () -> Void
    /// Live drag-reorder hooks (vertical translation): grabbing the header
    /// drags the WHOLE workspace card. Defaulted so the header stays
    /// constructible without reorder support (tests); SidebarShell always
    /// wires them.
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void

    @StateObject private var renameVM: WorkspaceTabRenameVM
    @State private var lastTapAt: Date?

    /// Click cadence required to enter rename: a second click on the label
    /// within this many seconds switches it to edit mode. Same 0.45s rule
    /// the old WorkspaceTabRow used.
    private static let editGapWindow: TimeInterval = 0.45

    init(workspace: Workspace,
         isCollapsed: Bool,
         hasAttention: Bool,
         hasBusy: Bool = false,
         isActive: Bool = false,
         reduceMotion: Bool,
         onToggleCollapse: @escaping () -> Void,
         onRename: @escaping (String) -> Void,
         onClose: @escaping () -> Void = {},
         onNewBrowserPane: @escaping () -> Void = {},
         onDragChanged: @escaping (CGFloat) -> Void = { _ in },
         onDragEnded: @escaping () -> Void = {}) {
        self.workspace = workspace
        self.isCollapsed = isCollapsed
        self.hasAttention = hasAttention
        self.hasBusy = hasBusy
        self.isActive = isActive
        self.reduceMotion = reduceMotion
        self.onToggleCollapse = onToggleCollapse
        self.onRename = onRename
        self.onClose = onClose
        self.onNewBrowserPane = onNewBrowserPane
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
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

    /// Busy bubbles up to the header only while collapsed — expanded
    /// workspaces show per-row spinners on the pane rows (same rule as
    /// attention, `PaneSubItemRow.statusGlyph`).
    static func showsBusyIndicator(isCollapsed: Bool, childBusyStates: [Bool]) -> Bool {
        isCollapsed && childBusyStates.contains(true)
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

            Image("sidebar-workspace")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .foregroundStyle(isActive ? Palette.cyan : Palette.subtleText)
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)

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

            Spacer(minLength: 0)

            // Busy spinner from collapsed children — same "bubble up only
            // while collapsed" rule as the attention dot.
            if hasBusy {
                ProgressView()
                    .controlSize(.mini)
                    .tint(Palette.cyan)
                    .scaleEffect(0.6)
                    .frame(width: 14, height: 14)
            }

            // Attention bubble from collapsed children (I4.7).
            if hasAttention {
                Circle()
                    .fill(Color(red: 0.97, green: 0.46, blue: 0.55))
                    .frame(width: 5, height: 5)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 8)
        .padding(.top, 5)
        .padding(.bottom, 4)
        .contentShape(Rectangle())
        .contextMenu {
            Button(String(localized: "sidebar.workspace.menu.rename")) {
                renameVM.startEditing(currentName: workspace.name)
            }
            if FeatureFlags.browserPane {
                Button(String(localized: "sidebar.workspace.menu.newBrowserPane")) {
                    onNewBrowserPane()
                }
            }
            Button(String(localized: "sidebar.workspace.menu.close"), role: .destructive) {
                onClose()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nustoRenameWorkspaceInSidebar)) { note in
            guard note.userInfo?["id"] as? UUID == workspace.id else { return }
            renameVM.startEditing(currentName: workspace.name)
        }
        // Live drag-reorder (ghostty-style): grabbing the header drags the
        // whole workspace card while siblings slide aside. minimumDistance
        // 4 keeps the label tap cadence, the chevron button and the
        // contextMenu working — same gesture coexistence as the tab bar
        // cells. Translation is measured in GLOBAL space: the offset is
        // applied to the card (an ancestor of this gesture's view), and in
        // .local that offset would feed back into the measurement.
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { value in
                    guard !renameVM.isEditing else { return }
                    onDragChanged(value.translation.height)
                }
                .onEnded { _ in
                    guard !renameVM.isEditing else { return }
                    onDragEnded()
                }
        )
    }

    /// I4.2: a lone click on the label is a no-op (it only arms the
    /// cadence); the second click within the window enters rename.
    private func handleTap() {
        guard !renameVM.isEditing else { return }
        // Tapping any other row confirms the in-flight rename elsewhere
        // (click-away = commit), independent of the AppKit click monitor.
        WorkspaceTabRenameVM.commitActive()
        let now = Date()
        if let last = lastTapAt, now.timeIntervalSince(last) < Self.editGapWindow {
            renameVM.startEditing(currentName: workspace.name)
            lastTapAt = nil
        } else {
            lastTapAt = now
        }
    }
}
