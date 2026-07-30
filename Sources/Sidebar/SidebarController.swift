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

enum SidebarDensity: String, Equatable {
    case compact
    case detailed
}

@MainActor
final class SidebarController: ObservableObject {
    static let compactWidth: CGFloat = 76
    static let defaultDetailedWidth: CGFloat = 240
    static let minDetailedWidth: CGFloat = 200
    static let maxDetailedWidth: CGFloat = 420
    static let densityPersistKey = "nusto.sidebar.density"
    /// Legacy preference retained for one-way migration from the old
    /// pinned/floating sidebar. It is intentionally not written anymore.
    static let pinPersistKey = "nusto.sidebar.isPinned"
    static let pinnedWidthPersistKey = "nusto.sidebar.pinnedWidth"
    static let collapsedKey = "nusto.sidebar.collapsedWorkspaces"

    @Published private(set) var density: SidebarDensity
    @Published private(set) var collapsedWorkspaces: Set<UUID> = SidebarController.loadCollapsed()
    /// User-resizable width used only in detailed mode.
    @Published private(set) var detailedWidth: CGFloat

    /// Set by the host so the density animation can collapse to 0ms when the user
    /// has Reduce Motion enabled. Default: full motion.
    var reduceMotion: () -> Bool = { false }

    static let densityAnimation = Animation.timingCurve(
        0.22, 0.80, 0.28, 1.00,
        duration: 0.24
    )
    static let densityAnimationReduced = Animation.linear(duration: 0)

    init() {
        let defaults = UserDefaults.standard
        if let stored = defaults.string(forKey: Self.densityPersistKey),
           let density = SidebarDensity(rawValue: stored) {
            self.density = density
        } else if defaults.object(forKey: Self.pinPersistKey) != nil {
            // Preserve the old user's intent: pinned becomes detailed;
            // floating/hidden becomes the new always-visible compact rail.
            self.density = defaults.bool(forKey: Self.pinPersistKey) ? .detailed : .compact
        } else {
            self.density = .compact
        }
        let storedWidth = UserDefaults.standard.double(forKey: Self.pinnedWidthPersistKey)
        let resolved = storedWidth > 0 ? CGFloat(storedWidth) : Self.defaultDetailedWidth
        self.detailedWidth = max(Self.minDetailedWidth,
                                 min(Self.maxDetailedWidth, resolved))
        // Complete the one-way migration immediately. The legacy key stays
        // untouched for downgrade safety, but future launches read only the
        // density preference once it exists.
        defaults.set(self.density.rawValue, forKey: Self.densityPersistKey)

        NotificationCenter.default.addObserver(
            forName: .nustoWorkspaceClosed,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let id = note.userInfo?["id"] as? UUID else { return }
            Task { @MainActor in self?.purgeCollapsedEntry(id) }
        }
    }

    var isCompact: Bool { density == .compact }

    /// The sidebar is permanently inline. Compact uses a fixed rail width;
    /// detailed mode restores the user's resizable width.
    var inlineWidth: CGFloat {
        isCompact ? Self.compactWidth : detailedWidth
    }

    /// Option C keeps compact mode workspace-first: tab rows are available
    /// only after expanding the sidebar, and still respect per-workspace fold.
    func showsTabRows(for workspaceId: UUID) -> Bool {
        !isCompact && !isCollapsed(workspaceId)
    }

    /// Update the detailed width, clamping to the allowed range. Called
    /// continuously from the SidebarShell's drag handle.
    func setDetailedWidth(_ width: CGFloat) {
        let clamped = max(Self.minDetailedWidth, min(Self.maxDetailedWidth, width))
        guard detailedWidth != clamped else { return }
        detailedWidth = clamped
    }

    /// Persist the current width once a drag ends. Called by the
    /// SidebarShell drag handle on `.onEnded`. Continuous writes during
    /// the drag are skipped — UserDefaults is fast but unnecessary at
    /// 60 fps.
    func persistDetailedWidth() {
        UserDefaults.standard.set(Double(detailedWidth), forKey: Self.pinnedWidthPersistKey)
    }

    func toggleDensity() {
        setDensity(isCompact ? .detailed : .compact)
    }

    func setDensity(_ newDensity: SidebarDensity) {
        guard density != newDensity else { return }
        WorkspaceTabRenameVM.commitActive()
        let animation = reduceMotion() ? Self.densityAnimationReduced : Self.densityAnimation
        withAnimation(animation) {
            density = newDensity
        }
        UserDefaults.standard.set(newDensity.rawValue, forKey: Self.densityPersistKey)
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
