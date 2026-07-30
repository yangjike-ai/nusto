// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// Sidebar row for a tab that is NOT its workspace's active tab (I4.5).
/// The active tab renders inside `SidebarActiveTabBlock` instead, so this
/// row stays slim: attention dot (only when pending) · name (or inline
/// rename field) · hover close ×. Single click activates the tab; a
/// second click within the cadence window renames; right-click offers
/// rename / close. (The ⌘N badge was removed — owner found it noise.)
struct SidebarInactiveTabRow: View {
    let workspaceId: UUID
    let tab: WorkspaceTab
    let hasAttention: Bool
    let hasBusy: Bool
    let onActivate: () -> Void
    let onClose: () -> Void
    let onRename: (String) -> Void
    /// Live drag-reorder hooks (vertical translation, ghostty-style —
    /// same pattern as `PaneSubItemRow`). Defaulted so the row stays
    /// constructible without reorder support; SidebarShell always wires
    /// them for the ungrouped tab stack.
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void

    @StateObject private var renameVM: WorkspaceTabRenameVM
    @State private var hovering = false
    @State private var lastTapAt: Date?

    init(workspaceId: UUID, tab: WorkspaceTab, hasAttention: Bool,
         hasBusy: Bool = false,
         onActivate: @escaping () -> Void, onClose: @escaping () -> Void,
         onRename: @escaping (String) -> Void,
         onDragChanged: @escaping (CGFloat) -> Void = { _ in },
         onDragEnded: @escaping () -> Void = {}) {
        self.workspaceId = workspaceId
        self.tab = tab
        self.hasAttention = hasAttention
        self.hasBusy = hasBusy
        self.onActivate = onActivate
        self.onClose = onClose
        self.onRename = onRename
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
        _renameVM = StateObject(wrappedValue: WorkspaceTabRenameVM(initialName: tab.name))
    }

    enum TapAction: Equatable {
        case activate, rename
    }

    /// Cadence decision (I4.5): a tap within `window` of the previous tap
    /// means rename; anything else activates. Extracted as a static so the
    /// rule is unit-testable — the same 0.45s cadence
    /// `WorkspaceTabBarCell` and this row's predecessor used.
    static func tapAction(lastTapAt: Date?, now: Date, window: TimeInterval = 0.45) -> TapAction {
        if let last = lastTapAt, now.timeIntervalSince(last) < window { return .rename }
        return .activate
    }

    static func showsBusyIndicator(
        hasBusy: Bool,
        isHovered: Bool,
        isEditing: Bool
    ) -> Bool {
        hasBusy && !isHovered && !isEditing
    }

    var body: some View {
        HStack(spacing: 7) {
            // No type icon on tab rows (P1: vendor chips live on the pane
            // sub-rows only). Attention is a small dot immediately before
            // the name; rendered only while pending so there's no empty
            // leading slot and the name keeps its natural text-start x.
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
                        .font(.system(size: 12))
                        .foregroundColor(Color(white: 0.55))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
            if !renameVM.isEditing && (hovering || hasBusy) {
                ZStack {
                    if hovering {
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundColor(Color(white: 0.45))
                        }
                        .buttonStyle(.plain)
                    } else if Self.showsBusyIndicator(
                        hasBusy: hasBusy,
                        isHovered: hovering,
                        isEditing: renameVM.isEditing
                    ) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .controlSize(.mini)
                            .tint(Palette.cyan)
                            .scaleEffect(0.6)
                    }
                }
                .frame(width: 14, height: 14)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering ? Color.white.opacity(0.04) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { handleTap() }
        .contextMenu {
            Button(String(localized: "sidebar.workspace.menu.rename")) {
                renameVM.startEditing(currentName: tab.name)
            }
            Button(String(localized: "sidebar.workspace.menu.close"), role: .destructive) {
                onClose()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nustoRenameTabInSidebar)) { note in
            guard note.userInfo?["id"] as? UUID == tab.id else { return }
            renameVM.startEditing(currentName: tab.name)
        }
        // Live drag-reorder (ghostty-style): the row follows the cursor
        // and siblings slide aside. minimumDistance 4 keeps the tap
        // cadence (activate / rename) and the contextMenu working — same
        // gesture coexistence as PaneSubItemRow. Translation is measured
        // in GLOBAL space: the offset is applied by the caller on an
        // ancestor, and in .local that offset would feed back into the
        // measurement.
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

    private func handleTap() {
        guard !renameVM.isEditing else { return }
        // Tapping any other row confirms the in-flight rename elsewhere
        // (click-away = commit), independent of the AppKit click monitor.
        WorkspaceTabRenameVM.commitActive()
        let now = Date()
        switch Self.tapAction(lastTapAt: lastTapAt, now: now) {
        case .rename:
            renameVM.startEditing(currentName: tab.name)
            lastTapAt = nil
        case .activate:
            lastTapAt = now
            onActivate()
        }
    }
}
