// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import Combine

/// Captured state needed to restore a closed pane to its previous
/// position in the workspace tree. Two cases:
///
/// 1. **Root close.** The pane was the workspace's root leaf. `parentSplit`
///    is nil. Restore = set the workspace tree's root back to `.leaf(pane)`.
///    (In practice the tree always has at least one leaf, so root close
///    only happens via the empty-workspace path in §A.9.)
///
/// 2. **Split close.** The pane was a child of a split node. `parentSplit`
///    is the original split node *with both children intact* (captured
///    before the close mutated the tree). `siblingFingerprintLeafId` is
///    a leaf id picked from the sibling subtree — restore walks the
///    current tree, finds the subtree containing that leaf, and swaps
///    it for `parentSplit`. If the sibling has since been closed (its
///    leaf id no longer exists), restoration is a no-op for that
///    snapshot — better than restoring at the wrong location.
struct PaneUndoSnapshot {
    let paneId: UUID
    let workspaceId: UUID
    /// The tab the pane lived in when it was closed. Restore must put
    /// the pane back into this specific tab — not the workspace's
    /// current active tab — so undo still works correctly once Phase B
    /// exposes tab switching.
    let tabId: UUID
    let pane: Pane
    /// The parent split node with both original children (closed pane
    /// + sibling). Nil if the closed pane was the workspace root.
    let parentSplit: PaneNode?
    /// A leaf id from the sibling subtree, used to locate the splice
    /// point on restore. Nil iff `parentSplit == nil`.
    let siblingFingerprintLeafId: UUID?
    let capturedAt: Date
    /// Name of the originating tab at capture time. Plan A: when the
    /// pane's close auto-closed the emptied tab, undo recreates the tab
    /// under this name. Snapshots built outside `AppModel.capturePaneSnapshot`
    /// leave it nil and never recreate a tab.
    var tabName: String? = nil
    /// Index of the originating tab in its workspace at capture time —
    /// undo re-inserts a recreated tab at the same position (clamped to
    /// the tab list's current bounds).
    var tabIndex: Int? = nil
    /// Plan A: true when this close auto-closed the emptied tab (the
    /// workspace still had other tabs). Set by `AppModel.autoCloseEmptiedTabs`
    /// after the detach; `restorePane` then recreates the tab instead of
    /// dropping the restore.
    var tabAutoClosed: Bool = false
}

/// Holds at most one quarantined slot. Single-slot — a second close
/// finalizes the previous one and replaces it. Bulk operations
/// (Close Other / Close All) capture as a `.batch` so a single Undo
/// restores everything at once.
@MainActor
final class PaneUndoBuffer: ObservableObject {
    @Published private(set) var current: Slot?

    enum Slot {
        case single(PaneUndoSnapshot)
        case batch([PaneUndoSnapshot])
    }

    /// Time after which the slot's PTYs are killed and the slot is cleared.
    static let quarantineDuration: TimeInterval = 5

    private var finalizeTask: Task<Void, Never>?
    private let onFinalize: (Slot) -> Void

    /// `onFinalize` is the closure that kills PTYs / removes from
    /// PaneTerminalRegistry. Called when 5s elapses or when a new
    /// capture replaces the slot.
    init(onFinalize: @escaping (Slot) -> Void) {
        self.onFinalize = onFinalize
    }

    func captureSingle(_ snapshot: PaneUndoSnapshot) {
        finalizePrevious()
        current = .single(snapshot)
        scheduleFinalize()
    }

    func captureBatch(_ snapshots: [PaneUndoSnapshot]) {
        guard !snapshots.isEmpty else { return }
        finalizePrevious()
        current = .batch(snapshots)
        scheduleFinalize()
    }

    /// Pop the slot for restoration. Caller is responsible for actually
    /// re-inserting into the tree and re-attaching surfaces.
    func popForRestore() -> Slot? {
        let slot = current
        finalizeTask?.cancel()
        finalizeTask = nil
        current = nil
        return slot
    }

    private func finalizePrevious() {
        if let slot = current { onFinalize(slot) }
        finalizeTask?.cancel()
        finalizeTask = nil
        current = nil
    }

    private func scheduleFinalize() {
        finalizeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.quarantineDuration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            guard let self else { return }
            guard let slot = self.current else { return }
            self.onFinalize(slot)
            self.current = nil
            self.finalizeTask = nil
        }
    }
}
