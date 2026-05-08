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

import Foundation
import Combine
import SwiftUI

@MainActor
final class SidebarController: ObservableObject {
    enum State: Equatable {
        case collapsed
        case expanded
    }

    static let expandedWidth: CGFloat = 240
    static let minPinnedWidth: CGFloat = 200
    static let maxPinnedWidth: CGFloat = 420
    static let pinPersistKey = "nusto.sidebar.isPinned"
    static let pinnedWidthPersistKey = "nusto.sidebar.pinnedWidth"
    static let collapsedKey = "nusto.sidebar.collapsedWorkspaces"

    @Published private(set) var state: State = .collapsed
    @Published private(set) var isPinned: Bool
    @Published private(set) var collapsedWorkspaces: Set<UUID> = SidebarController.loadCollapsed()
    /// Width of the inline (pinned) sidebar. Drag-resizable via the
    /// trailing edge handle in `SidebarShell`. Floating mode always uses
    /// `expandedWidth` so the overlay panel doesn't visually shrink with
    /// the user's pinned preference.
    @Published var pinnedWidth: CGFloat

    /// Set by the host so the pin animation can collapse to 0ms when the user
    /// has Reduce Motion enabled. Default: full motion.
    var reduceMotion: () -> Bool = { false }

    /// Animation envelope for the pin↔float transition. Single source of truth
    /// — used by `togglePin()` and by callers that animate dependent layout.
    static let pinAnimation = Animation.easeInOut(duration: 0.25)
    static let pinAnimationReduced = Animation.linear(duration: 0)

    private let hoverDelay: Duration
    private let hoverExitDelay: Duration
    private var hoverTask: Task<Void, Never>?

    init(hoverDelay: Duration = .milliseconds(150),
         hoverExitDelay: Duration = .milliseconds(140)) {
        self.hoverDelay = hoverDelay
        self.hoverExitDelay = hoverExitDelay
        let pinned = UserDefaults.standard.bool(forKey: Self.pinPersistKey)
        self.isPinned = pinned
        self.state = pinned ? .expanded : .collapsed
        let storedWidth = UserDefaults.standard.double(forKey: Self.pinnedWidthPersistKey)
        let resolved = storedWidth > 0 ? CGFloat(storedWidth) : Self.expandedWidth
        self.pinnedWidth = max(Self.minPinnedWidth,
                               min(Self.maxPinnedWidth, resolved))

        NotificationCenter.default.addObserver(
            forName: .nustoWorkspaceClosed,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let id = note.userInfo?["id"] as? UUID else { return }
            Task { @MainActor in self?.purgeCollapsedEntry(id) }
        }
    }

    /// Inline width occupied in the layout.
    /// - Pinned: user-resizable sidebar width, pushes main content right.
    /// - Unpinned: 0, sidebar (when visible) floats over main content.
    var inlineWidth: CGFloat {
        isPinned ? pinnedWidth : 0
    }

    /// Update the pinned width, clamping to the allowed range. Called
    /// continuously from the SidebarShell's drag handle.
    func setPinnedWidth(_ width: CGFloat) {
        let clamped = max(Self.minPinnedWidth, min(Self.maxPinnedWidth, width))
        guard pinnedWidth != clamped else { return }
        pinnedWidth = clamped
    }

    /// Persist the current width once a drag ends. Called by the
    /// SidebarShell drag handle on `.onEnded`. Continuous writes during
    /// the drag are skipped — UserDefaults is fast but unnecessary at
    /// 60 fps.
    func persistPinnedWidth() {
        UserDefaults.standard.set(Double(pinnedWidth), forKey: Self.pinnedWidthPersistKey)
    }

    /// True when the sidebar visual is currently in the view tree. Always
    /// true when pinned; only true when expanded if floating. Drives the
    /// hover-show / hover-hide transition for the floating panel.
    var shellRendered: Bool {
        isPinned || isOverlayVisible
    }

    /// True when sidebar should be drawn as an overlay panel sliding in from the left.
    var isOverlayVisible: Bool {
        !isPinned && state == .expanded
    }

    func hoverEntered() {
        guard !isPinned else { return }
        // Cancelling here is what stops a pending collapse from firing while
        // the cursor briefly leaves and returns (e.g. mid transition animation).
        hoverTask?.cancel()
        if state == .expanded { return }
        hoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.hoverDelay ?? .milliseconds(150))
            if Task.isCancelled { return }
            self?.state = .expanded
        }
    }

    func hoverExited() {
        guard !isPinned else { return }
        hoverTask?.cancel()
        if state == .collapsed { return }
        // Defer the actual collapse so a quick re-enter (e.g. hit-test flapping
        // during the slide-in transition) can cancel it before it fires.
        hoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.hoverExitDelay ?? .milliseconds(140))
            if Task.isCancelled { return }
            self?.state = .collapsed
        }
    }

    func togglePin() {
        let animation = reduceMotion() ? Self.pinAnimationReduced : Self.pinAnimation
        // Cancel any in-flight hover task so a delayed collapse doesn't fire
        // mid-animation and rip the shell out of the tree while the morph is
        // still interpolating.
        hoverTask?.cancel()
        withAnimation(animation) {
            isPinned.toggle()
            state = isPinned ? .expanded : .collapsed
        }
        UserDefaults.standard.set(isPinned, forKey: Self.pinPersistKey)
    }

    // MARK: - Per-workspace fold-state persistence

    func isCollapsed(_ id: UUID) -> Bool {
        collapsedWorkspaces.contains(id)
    }

    func toggleCollapsed(_ id: UUID) {
        if collapsedWorkspaces.contains(id) {
            collapsedWorkspaces.remove(id)
        } else {
            collapsedWorkspaces.insert(id)
        }
        persistCollapsed()
    }

    func purgeCollapsedEntry(_ id: UUID) {
        guard collapsedWorkspaces.contains(id) else { return }
        collapsedWorkspaces.remove(id)
        persistCollapsed()
    }

    private func persistCollapsed() {
        UserDefaults.standard.set(
            collapsedWorkspaces.map { $0.uuidString }.sorted(),
            forKey: Self.collapsedKey
        )
    }

    private static func loadCollapsed() -> Set<UUID> {
        guard let raw = UserDefaults.standard.array(forKey: collapsedKey) as? [String] else {
            return []
        }
        return Set(raw.compactMap(UUID.init(uuidString:)))
    }
}
