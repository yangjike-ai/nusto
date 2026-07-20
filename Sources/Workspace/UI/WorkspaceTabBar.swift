// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

enum WorkspaceChromeMode: Equatable {
    case pinned
    case floating
}

struct WorkspaceTabBar: View {

    static let stripHeight: CGFloat = 32
    static let spotHeight: CGFloat = 31
    /// Tab strip leading inset. 4pt since P2.5 — minimal cosmetic pad so the
    /// first tab doesn't crowd the window's rounded corner (owner-approved
    /// after real-window verification; the old 80pt traffic-light offset was
    /// dropped — the strip renders fully below the traffic lights).
    /// `activeSpotFrame` reads the same constant so spot frame and card gap
    /// stay aligned.
    static let floatingLeadingInset: CGFloat = 4
    static let minTabWidth: CGFloat = 60
    static let maxTabWidth: CGFloat = 180
    /// Width of the "+" button at the strip's trailing end.
    static let plusButtonWidth: CGFloat = 32
    /// Minimum trailing spacer after the "+" button.
    static let trailingSpacerMinLength: CGFloat = 24
    /// Coordinate-space name of the gallery-mode ScrollView, used to sample
    /// the strip's horizontal scroll offset (P2.10).
    private static let scrollCoordinateSpace = "nusto.tabStripScroll"

    /// Per-tab equal-share width within [minTabWidth, maxTabWidth].
    /// When tabs would all hit the min and still overflow, the caller
    /// (the View body) switches to gallery scroll mode and still
    /// uses minTabWidth (returned here).
    static func perTabWidth(availableWidth: CGFloat, tabCount: Int) -> CGFloat {
        guard tabCount > 0 else { return minTabWidth }
        let share = availableWidth / CGFloat(tabCount)
        return min(max(share, minTabWidth), maxTabWidth)
    }

    /// True iff even at minTabWidth the tabs would overflow the
    /// available width — in which case the View body wraps everything
    /// in a horizontal ScrollView with auto-center on the active tab.
    static func needsGalleryScroll(availableWidth: CGFloat, tabCount: Int) -> Bool {
        guard tabCount > 0 else { return false }
        return minTabWidth * CGFloat(tabCount) > availableWidth
    }

    /// Single geometry source for the active spot's frame — consumed by the
    /// spot's offset (below) and by the pane card's hairline gap
    /// (`ContentView.cardGapRect`), so the two can never drift apart (P2.4).
    ///
    /// `containerWidth` is the tab bar's width, which equals the pane card's
    /// width (same `VStack(spacing: 0)`, no intermediate padding). The
    /// strip's usable width subtracts the leading inset, the "+" button and
    /// the trailing spacer — the same budget `content(containerWidth:)`
    /// computes from the GeometryReader.
    ///
    /// Returns the frame in strip-content coordinates; in gallery-scroll
    /// mode these are the ScrollView's content coordinates, so callers
    /// drawing outside the strip must translate by the strip's scroll
    /// offset (P2.10). `nil` only when there is no active tab.
    static func activeSpotFrame(containerWidth: CGFloat, tabCount: Int, activeIndex: Int?) -> CGRect? {
        guard let activeIndex, tabCount > 0 else { return nil }
        let availableWidth = max(0, containerWidth - Self.floatingLeadingInset - Self.plusButtonWidth - Self.trailingSpacerMinLength)
        let perTab = perTabWidth(availableWidth: availableWidth, tabCount: tabCount)
        return CGRect(
            x: Self.floatingLeadingInset + CGFloat(activeIndex) * perTab,
            y: 1,
            width: perTab,
            height: spotHeight
        )
    }

    /// A skirt is drawn only when a neighbour exists on that side — the same
    /// rule in both chrome modes (P2.7; the `mode == .floating ||` prefix was
    /// dropped with the 80pt inset). At the strip's leading edge (x = 0) a
    /// leading skirt would paint outside the pane card.
    static func showsLeadingSkirt(activeIndex: Int) -> Bool {
        activeIndex != 0
    }

    static func showsTrailingSkirt(activeIndex: Int, tabCount: Int) -> Bool {
        activeIndex != tabCount - 1
    }

    let workspace: Workspace
    let mode: WorkspaceChromeMode
    @ObservedObject var aiRegistry: PaneAIRegistry  // share .shared singleton at call site
    let onSelectTab: (UUID) -> Void
    let onCloseTab:  (UUID) -> Void
    let onNewTab:    () -> Void
    let onRenameTab: (UUID, String) -> Void   // (tabId, newName)
    /// (fromIndex, toIndex) — toIndex is the post-removal index, matching
    /// `WorkspaceController.moveTab`'s convention. Defaulted so the bar
    /// stays constructible without reorder support (previews, tests);
    /// ContentView always wires it. `var`, not `let`: a `let` with an
    /// initial value is excluded from the memberwise initializer.
    var onMoveTab: (_ fromIndex: Int, _ toIndex: Int) -> Void = { _, _ in }

    var body: some View {
        GeometryReader { geo in
            content(containerWidth: max(0, geo.size.width))
        }
        .frame(height: Self.stripHeight, alignment: .bottom)
        .animation(WorkspaceTabBarAnimation.standard, value: workspace.activeTabId)
        .animation(WorkspaceTabBarAnimation.standard, value: workspace.tabs.count)
    }

    @ViewBuilder
    private func content(containerWidth: CGFloat) -> some View {
        let availableWidth = max(0, containerWidth - leadingInset - Self.plusButtonWidth - Self.trailingSpacerMinLength)
        let perTab = Self.perTabWidth(availableWidth: availableWidth, tabCount: workspace.tabs.count)
        let scrolls = Self.needsGalleryScroll(availableWidth: availableWidth, tabCount: workspace.tabs.count)
        let spotFrame = Self.activeSpotFrame(
            containerWidth: containerWidth,
            tabCount: workspace.tabs.count,
            activeIndex: activeTabIndex
        )

        if scrolls {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    tabZStack(perTab: perTab, spotFrame: spotFrame)
                        .background(
                            // Sample the strip's horizontal scroll offset so
                            // ContentView can translate the pane card's
                            // hairline gap (P2.10) — same PreferenceKey
                            // pattern as SidebarShell's WorkspaceScrollOffsetKey.
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: TabStripScrollOffsetKey.self,
                                    value: [workspace.id: max(0, -geo.frame(in: .named(Self.scrollCoordinateSpace)).minX)]
                                )
                            }
                        )
                }
                .coordinateSpace(name: Self.scrollCoordinateSpace)
                .onChange(of: workspace.activeTabId) { newId in
                    withAnimation(WorkspaceTabBarAnimation.standard) {
                        proxy.scrollTo(newId, anchor: .center)
                    }
                }
            }
        } else {
            tabZStack(perTab: perTab, spotFrame: spotFrame)
        }
    }

    @ViewBuilder
    private func tabZStack(perTab: CGFloat, spotFrame: CGRect?) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let activeIdx = activeTabIndex, let spotFrame {
                WorkspaceTabBarSpot(
                    width: spotFrame.width,
                    height: Self.spotHeight,
                    topLeadingRadius: topLeadingRadiusFor(activeIdx),
                    topTrailingRadius: topTrailingRadiusFor(activeIdx),
                    showsLeadingSkirt: Self.showsLeadingSkirt(activeIndex: activeIdx),
                    showsTrailingSkirt: Self.showsTrailingSkirt(activeIndex: activeIdx, tabCount: workspace.tabs.count)
                )
                .offset(x: spotFrame.minX, y: spotFrame.minY)
            }
            HStack(spacing: 0) {
                Spacer().frame(width: leadingInset)
                ForEach(Array(workspace.tabs.enumerated()), id: \.element.id) { idx, tab in
                    // Insertion gap for slot `idx` (this cell's leading
                    // edge). Zero net width: the 6pt hit strip straddles
                    // the cell boundary via negative padding.
                    TabDropGap { draggedId in
                        performTabDrop(draggedId, intoSlot: idx)
                    }
                    let isActive = tab.id == workspace.activeTabId
                    let nextIsActive = (idx + 1 < workspace.tabs.count)
                        && (workspace.tabs[idx + 1].id == workspace.activeTabId)
                    let isLast = idx == workspace.tabs.count - 1
                    let hasAttention = !isActive && tab.paneTree.allPaneIds.contains { aiRegistry.hasAttention($0) }
                    // Show a trailing divider on inactive cells whose right neighbor
                    // is also inactive. Suppress around the active cell so the
                    // hairline doesn't clash with the active spot's skirt arc.
                    let showsTrailingDivider = !isLast && !isActive && !nextIsActive
                    WorkspaceTabBarCell(
                        tab: tab, idx: idx, perTab: perTab,
                        isActive: isActive, hasAttention: hasAttention,
                        showsTrailingDivider: showsTrailingDivider,
                        onSelect: { onSelectTab(tab.id) },
                        onRename: { newName in onRenameTab(tab.id, newName) }
                    )
                    .id(tab.id)
                }
                // Final insertion slot: trailing edge of the last cell,
                // before the + button.
                TabDropGap { draggedId in
                    performTabDrop(draggedId, intoSlot: workspace.tabs.count)
                }
                Button(action: onNewTab) {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .light))
                        .foregroundColor(Color(white: 0.55))
                        .frame(width: Self.plusButtonWidth, height: Self.spotHeight)
                }
                .buttonStyle(.plain)
                Spacer(minLength: Self.trailingSpacerMinLength)
            }
        }
    }

    private var leadingInset: CGFloat {
        Self.floatingLeadingInset
    }

    private var activeTabIndex: Int? {
        workspace.tabs.firstIndex(where: { $0.id == workspace.activeTabId })
    }

    /// Resolves a tab drop at insertion `slot` (0 = before the first
    /// cell, `tabs.count` = after the last) into an `onMoveTab` call.
    /// Returns false when the payload's tab isn't in this workspace
    /// (e.g. a drag from another window's tab bar) or the drop would be
    /// a no-op, so SwiftUI plays the reject animation.
    private func performTabDrop(_ draggedId: UUID, intoSlot slot: Int) -> Bool {
        guard let fromIndex = workspace.tabs.firstIndex(where: { $0.id == draggedId }) else { return false }
        // The slot is expressed against the pre-move array; convert to
        // moveTab's post-removal index convention.
        let toIndex = slot > fromIndex ? slot - 1 : slot
        guard toIndex != fromIndex else { return false }
        onMoveTab(fromIndex, toIndex)
        return true
    }

    /// Outer corner = 12pt; inner = 8pt. Leftmost active → TL outer (12);
    /// otherwise → TL inner (8). Mirror for TR.
    private func topLeadingRadiusFor(_ idx: Int) -> CGFloat {
        idx == 0 ? 12 : 8
    }

    private func topTrailingRadiusFor(_ idx: Int) -> CGFloat {
        idx == workspace.tabs.count - 1 ? 12 : 8
    }

    /// Name for a brand-new tab. Derived from the workspace's cwd
    /// (abbreviated to `~/…`), or `"~"` if no cwd is set — the latter
    /// matches where a fresh shell pane will actually `pwd` to.
    /// Captured at creation time — subsequent `cd` in the shell does
    /// NOT update the tab name (per spec: 1-time snapshot).
    static func defaultTabName(for workspace: Workspace) -> String {
        guard let cwdURL = workspace.cwd else { return "~" }
        let path = cwdURL.path
        let home = NSString(string: NSHomeDirectory()).expandingTildeInPath
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    /// Returns `"⌘1"`, `"⌘2"`, ..., `"⌘9"` for tab indices 0–8. nil for index 9+.
    /// Used as a small visual hint on the tab.
    static func shortcutLabel(forIndex idx: Int) -> String? {
        guard idx >= 0, idx < 9 else { return nil }
        return "⌘\(idx + 1)"
    }
}

private struct WorkspaceTabBarCell: View {
    let tab: WorkspaceTab
    let idx: Int
    let perTab: CGFloat
    let isActive: Bool
    let hasAttention: Bool
    let showsTrailingDivider: Bool
    let onSelect: () -> Void
    let onRename: (String) -> Void

    @StateObject private var renameVM: WorkspaceTabRenameVM
    @State private var lastTapAt: Date?

    private static let editGapWindow: TimeInterval = 0.45
    private static let shortcutSlotWidth: CGFloat = 20
    private static let dotSlotWidth: CGFloat = 10

    init(tab: WorkspaceTab, idx: Int, perTab: CGFloat, isActive: Bool, hasAttention: Bool,
         showsTrailingDivider: Bool,
         onSelect: @escaping () -> Void, onRename: @escaping (String) -> Void) {
        self.tab = tab
        self.idx = idx
        self.perTab = perTab
        self.isActive = isActive
        self.hasAttention = hasAttention
        self.showsTrailingDivider = showsTrailingDivider
        self.onSelect = onSelect
        self.onRename = onRename
        _renameVM = StateObject(wrappedValue: WorkspaceTabRenameVM(initialName: tab.name))
    }

    var body: some View {
        // The shortcut slot is reserved only when the badge is actually shown,
        // so narrow tabs don't waste centering space on an empty trailing area.
        let showsShortcut = !renameVM.isEditing
            && perTab >= 90
            && WorkspaceTabBar.shortcutLabel(forIndex: idx) != nil
        let rightSlotWidth: CGFloat = showsShortcut ? Self.shortcutSlotWidth : Self.dotSlotWidth

        HStack(spacing: 6) {
            // Left slot: attention dot (always reserved for layout balance).
            ZStack {
                if hasAttention {
                    Circle()
                        .fill(Color(red: 1.0, green: 0.32, blue: 0.32))
                        .frame(width: 5, height: 5)
                        .overlay(Circle().strokeBorder(Color.black.opacity(0.45), lineWidth: 0.5))
                }
            }
            .frame(width: Self.dotSlotWidth, height: 10)

            // Middle: name (or rename field) — center-aligned so the visible
            // text reads as centered in the cell, biased slightly leftward
            // when the ⌘N badge is shown on the right.
            ZStack {
                if renameVM.isEditing {
                    TabRenameField(vm: renameVM, onCommit: { newName in
                        onRename(newName)
                    })
                } else {
                    Text(tab.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }

            // Right slot: ⌘N hint when shown; otherwise empty (matches dot
            // width so an unshortcutted cell stays symmetrically centered).
            ZStack {
                if showsShortcut, let label = WorkspaceTabBar.shortcutLabel(forIndex: idx) {
                    Text(label)
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.45))
                }
            }
            .frame(width: rightSlotWidth, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .frame(width: perTab, height: WorkspaceTabBar.spotHeight)
        .opacity(isActive ? 1.0 : 0.55)
        .overlay(alignment: .trailing) {
            // Hit-area hint between adjacent inactive cells. Placed AFTER
            // the .opacity modifier so it stays at full opacity instead of
            // being dimmed along with the inactive-cell text.
            if showsTrailingDivider {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 0.5)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            // Cadence-based rename trigger on second click on active tab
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
                onSelect()
            }
        }
        .contextMenu {
            Button(String(localized: "sidebar.workspace.menu.rename")) {
                renameVM.startEditing(currentName: tab.name)
            }
        }
        // Drag-to-reorder (spec P4). `.draggable` has a built-in minimum
        // distance, so the tap cadence above and the right-click menu
        // keep working — same coexistence as the sidebar workspace rows
        // (SidebarShell.swift). Drops are handled by the TabDropGap
        // views between cells, not on the cell itself.
        .draggable(TabDragPayload(tabId: tab.id)) {
            TabDragPreview(name: tab.name)
        }
    }
}

/// Horizontal scroll offsets of gallery-mode tab strips, keyed by workspace
/// id (one tab bar is mounted per workspace, so the values are merged into
/// a dictionary rather than last-write-wins). Written from a hidden
/// GeometryReader inside each strip's ScrollView; consumed by ContentView
/// to translate the pane card's hairline gap (P2.10). Entries for closed
/// workspaces linger harmlessly — lookups are by live workspace id only.
struct TabStripScrollOffsetKey: PreferenceKey {
    static let defaultValue: [UUID: CGFloat] = [:]
    static func reduce(value: inout [UUID: CGFloat], nextValue: () -> [UUID: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Insertion gap between tab cells — a 6pt-wide drop zone straddling a
/// cell boundary. Rotated-90° version of the sidebar's `DropGap`
/// (SidebarShell.swift:567-598): while a tab payload hovers, a 2pt cyan
/// Capsule marks the exact insertion edge. No live cell shuffling
/// (spec P4.2). Negative horizontal padding gives it zero net layout
/// width so the strip's geometry (perTabWidth / activeSpotFrame) is
/// unaffected; `.zIndex(1)` keeps its hit strip above the cell faces.
private struct TabDropGap: View {
    /// Returns true if the drop was applied. SwiftUI uses the return
    /// value to pick the visual accept/reject feedback.
    let perform: (UUID) -> Bool

    @State private var hovering = false

    var body: some View {
        ZStack {
            Color.clear
            if hovering {
                Capsule()
                    .fill(Palette.cyan)
                    .frame(width: 2)
                    .padding(.vertical, 6)
            }
        }
        .frame(width: 6, height: WorkspaceTabBar.spotHeight)
        .contentShape(Rectangle())
        .dropDestination(for: TabDragPayload.self) { items, _ in
            guard let payload = items.first else { return false }
            return perform(payload.tabId)
        } isTargeted: { value in
            hovering = value
        }
        .padding(.horizontal, -3)
        .zIndex(1)
    }
}

/// Floating preview under the cursor while dragging a tab cell. Mimics
/// the cell's name pill so the drag visual reads as "the tab you
/// grabbed" rather than SwiftUI's default ghosted text snippet —
/// mirrors `WorkspaceDragPreview` in the sidebar.
private struct TabDragPreview: View {
    let name: String

    var body: some View {
        Text(name)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundColor(.white)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.78))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Palette.cyan.opacity(0.45), lineWidth: 0.5)
                    )
            )
            .frame(maxWidth: 200)
    }
}
