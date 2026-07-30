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

/// Recursive split tree. Each node is either a leaf (single pane) or a split (two children).
indirect enum PaneNode: Equatable {
    case leaf(Pane)
    case split(id: UUID, direction: SplitDirection, ratio: Double, left: PaneNode, right: PaneNode)
}

enum SplitDirection: String, Codable {
    case horizontal  // children stacked vertically (split top/bottom)
    case vertical    // children side-by-side (split left/right)
}

struct PaneTree: Equatable {
    private(set) var root: PaneNode
    private(set) var focusedPaneId: UUID?
    /// Plan 3 §A.9: when the user closes the last pane in a workspace
    /// we keep the workspace alive (no auto-spawn, no auto-close) but
    /// the visible tree is empty. `root` is left at its last value as
    /// a placeholder; this flag tells leaf accessors to behave as
    /// though the tree is empty. Restoring or splitting clears the
    /// flag and re-installs a real leaf.
    private(set) var isEmpty: Bool = false

    init(_ root: PaneNode) {
        self.root = root
        self.focusedPaneId = Self.firstLeafId(in: root)
    }

    var leafCount: Int { isEmpty ? 0 : Self.count(in: root) }
    var allPaneIds: [UUID] { isEmpty ? [] : Self.allIds(in: root) }
    var allPanes: [Pane] { isEmpty ? [] : Self.allLeaves(in: root) }

    private static func allLeaves(in node: PaneNode) -> [Pane] {
        switch node {
        case .leaf(let p): return [p]
        case .split(_, _, _, let l, let r): return allLeaves(in: l) + allLeaves(in: r)
        }
    }

    mutating func splitRight(of paneId: UUID, with newPane: Pane) {
        // Plan 3 §A.9: when the workspace was emptied, "split" with no
        // anchor falls through to "install as new root" so the user's
        // CTA / ⌘T from EmptyWorkspaceView reseeds a real pane.
        if isEmpty {
            root = .leaf(newPane)
            focusedPaneId = newPane.id
            isEmpty = false
            return
        }
        root = Self.splitting(
            node: root, paneId: paneId,
            direction: .vertical, newPane: newPane, putNewOn: .right
        )
        focusedPaneId = newPane.id
    }

    mutating func splitDown(of paneId: UUID, with newPane: Pane) {
        if isEmpty { reseedRoot(with: newPane); return }
        root = Self.splitting(
            node: root, paneId: paneId,
            direction: .horizontal, newPane: newPane, putNewOn: .right
        )
        focusedPaneId = newPane.id
    }

    mutating func splitLeft(of paneId: UUID, with newPane: Pane) {
        if isEmpty { reseedRoot(with: newPane); return }
        root = Self.splitting(
            node: root, paneId: paneId,
            direction: .vertical, newPane: newPane, putNewOn: .left
        )
        focusedPaneId = newPane.id
    }

    mutating func splitUp(of paneId: UUID, with newPane: Pane) {
        if isEmpty { reseedRoot(with: newPane); return }
        root = Self.splitting(
            node: root, paneId: paneId,
            direction: .horizontal, newPane: newPane, putNewOn: .left
        )
        focusedPaneId = newPane.id
    }

    /// Plan 3 §A.9: install `newPane` as the workspace's new root and
    /// clear the empty-state flag. Used by `splitFocused*` paths when
    /// the user's focused-pane lookup returns nothing because the tree
    /// is empty.
    private mutating func reseedRoot(with newPane: Pane) {
        root = .leaf(newPane)
        focusedPaneId = newPane.id
        isEmpty = false
    }

    /// Plan 3 §A.9: external entry point for "spawn a fresh pane in an
    /// empty workspace" — called by the EmptyWorkspaceView CTA when
    /// the user has no focused pane to splitFromInside. No-op when the
    /// tree isn't empty.
    mutating func reseedIfEmpty(with newPane: Pane) {
        guard isEmpty else { return }
        reseedRoot(with: newPane)
    }

    mutating func close(paneId: UUID) {
        if let collapsed = Self.removing(node: root, paneId: paneId) {
            root = collapsed
            if focusedPaneId == paneId {
                focusedPaneId = Self.firstLeafId(in: root)
            }
        } else {
            // Plan 3 §A.9: closing the last pane in a workspace flips
            // `isEmpty` and clears the focused id. The workspace stays
            // alive — Plan 3's EmptyWorkspaceView takes over and
            // surfaces a "+ New Pane" CTA. Restoring (undo) or splitting
            // (new pane) re-installs a real leaf and clears the flag.
            isEmpty = true
            focusedPaneId = nil
        }
    }

    // MARK: - Plan 3 undo support

    /// Snapshot enough information to restore a leaf to its current
    /// position later. Walks the tree to find the leaf, captures its
    /// immediate parent split node (with both children intact) and a
    /// fingerprint leaf id from the sibling subtree.
    ///
    /// `parentSplit == nil` means the leaf is the workspace root.
    /// `parentSplit != nil` means the snapshot's restoration step finds
    /// the sibling subtree by `siblingFingerprintLeafId` and replaces
    /// it with `parentSplit` to put the leaf back.
    func undoSnapshot(of paneId: UUID) -> (pane: Pane, parentSplit: PaneNode?, siblingFingerprintLeafId: UUID?)? {
        switch root {
        case .leaf(let p) where p.id == paneId:
            return (p, nil, nil)
        case .leaf:
            return nil
        case .split:
            return Self.findUndoSnapshot(paneId: paneId, in: root)
        }
    }

    private static func findUndoSnapshot(
        paneId: UUID, in node: PaneNode
    ) -> (pane: Pane, parentSplit: PaneNode?, siblingFingerprintLeafId: UUID?)? {
        guard case .split(_, _, _, let l, let r) = node else { return nil }
        // Direct child match.
        if case .leaf(let lp) = l, lp.id == paneId {
            return (lp, node, firstLeafId(in: r))
        }
        if case .leaf(let rp) = r, rp.id == paneId {
            return (rp, node, firstLeafId(in: l))
        }
        // Recurse.
        if let hit = findUndoSnapshot(paneId: paneId, in: l) { return hit }
        if let hit = findUndoSnapshot(paneId: paneId, in: r) { return hit }
        return nil
    }

    /// Splice a saved parent split back into the tree at the location
    /// of its sibling's fingerprint leaf. Used by Plan 3's undo close.
    /// No-op if `siblingFingerprintLeafId` is no longer in the tree.
    /// When `parentSplit == nil` (the closed pane was the root), the
    /// pane is reinstalled as the new root only if the current root has
    /// no leaves (Plan 3 §A.9 empty-workspace path).
    mutating func restoreFromUndo(
        pane: Pane, parentSplit: PaneNode?, siblingFingerprintLeafId: UUID?,
        currentlyFocusedPane: UUID? = nil
    ) {
        if let parentSplit, let fingerprint = siblingFingerprintLeafId,
           !isEmpty,
           Self.containing(node: root, paneId: fingerprint) {
            root = Self.replaceSubtree(
                in: root,
                containingLeaf: fingerprint,
                with: parentSplit
            )
            focusedPaneId = pane.id
            return
        }
        // Root case: the closed pane was the workspace root, OR the
        // sibling has since been closed too. If the tree is currently
        // empty (Plan 3 §A.9), reinstall this leaf as the new root.
        // Otherwise we'd risk colliding with an unrelated pane that
        // happens to live where the snapshot used to.
        if isEmpty {
            root = .leaf(pane)
            focusedPaneId = pane.id
            isEmpty = false
        }
        // Else: snapshot's anchor is gone and the workspace has new
        // content — leave it alone. The PTY will be reaped when the
        // buffer finalizes.
    }

    /// Walks the tree and rebuilds it with the subtree containing
    /// `leafId` (anywhere in its descendants) replaced by `replacement`.
    /// Caller should `containing()` first; this returns the input
    /// unchanged if no match is found.
    private static func replaceSubtree(
        in node: PaneNode, containingLeaf leafId: UUID, with replacement: PaneNode
    ) -> PaneNode {
        // The deepest match wins: when the target subtree IS this node,
        // replace; otherwise recurse into the side that contains the leaf.
        switch node {
        case .leaf(let p):
            return p.id == leafId ? replacement : node
        case .split(let id, let dir, let ratio, let l, let r):
            // If this split has a direct leaf child matching, replace
            // exactly that side. Otherwise recurse.
            if case .leaf(let lp) = l, lp.id == leafId {
                return .split(id: id, direction: dir, ratio: ratio, left: replacement, right: r)
            }
            if case .leaf(let rp) = r, rp.id == leafId {
                return .split(id: id, direction: dir, ratio: ratio, left: l, right: replacement)
            }
            if containing(node: l, paneId: leafId) {
                return .split(
                    id: id, direction: dir, ratio: ratio,
                    left: replaceSubtree(in: l, containingLeaf: leafId, with: replacement),
                    right: r
                )
            }
            if containing(node: r, paneId: leafId) {
                return .split(
                    id: id, direction: dir, ratio: ratio,
                    left: l,
                    right: replaceSubtree(in: r, containingLeaf: leafId, with: replacement)
                )
            }
            return node
        }
    }

    mutating func focus(paneId: UUID) {
        guard allPaneIds.contains(paneId) else { return }
        focusedPaneId = paneId
    }

    /// Synchronous tree membership check used by attention gating to
    /// answer "is this pane visible in the active workspace right now"
    /// without going through the lagged `PaneAIRegistry.focusedPaneId`
    /// mirror.
    func contains(_ paneId: UUID) -> Bool {
        Self.containing(node: root, paneId: paneId)
    }

    /// Walks every leaf in the tree, lets the caller produce a new Pane
    /// for each one, and rebuilds the tree with the updated leaves. Used
    /// at app-quit time to capture each pane's current cwd into the
    /// persisted Pane struct without changing the tree's shape.
    mutating func updateLeaves(_ transform: (Pane) -> Pane) {
        root = Self.updating(node: root, transform: transform)
    }

    /// Permutes leaf payloads to match `orderedPaneIds` (the new DFS leaf
    /// order) without touching the split skeleton: split ids, directions,
    /// and ratios stay put, so the layout shape is unchanged. `orderedPaneIds`
    /// must be a permutation of `allPaneIds` — anything else is a no-op.
    /// Implemented via `updateLeaves`: the i-th DFS slot receives the Pane
    /// payload whose id sits at position i of the new order. Pane ids are
    /// preserved, so terminal PTYs/scrollback survive the reorder.
    mutating func reorderLeaves(orderedPaneIds: [UUID]) {
        let panes = allPanes
        guard !panes.isEmpty,
              orderedPaneIds.count == panes.count,
              Set(orderedPaneIds) == Set(panes.map(\.id)) else { return }
        var payloadById: [UUID: Pane] = [:]
        for pane in panes { payloadById[pane.id] = pane }
        var ordered = orderedPaneIds.compactMap { payloadById[$0] }.makeIterator()
        updateLeaves { _ in ordered.next()! }
    }

    /// Replace a specific split node's ratio. Identified by the split's
    /// stable UUID (added in commit df82c52). No-op if `splitId` does not
    /// resolve to any split in the tree. Only the matching node's ratio
    /// changes; ids, directions, and child subtrees are preserved.
    mutating func setSplitRatio(splitId: UUID, to ratio: Double) {
        root = Self.settingRatio(node: root, splitId: splitId, ratio: ratio)
    }

    // MARK: - Private static recursion helpers

    private enum Side { case left, right }

    private static func count(in node: PaneNode) -> Int {
        switch node {
        case .leaf: 1
        case .split(_, _, _, let l, let r): count(in: l) + count(in: r)
        }
    }

    private static func allIds(in node: PaneNode) -> [UUID] {
        switch node {
        case .leaf(let p): [p.id]
        case .split(_, _, _, let l, let r): allIds(in: l) + allIds(in: r)
        }
    }

    private static func firstLeafId(in node: PaneNode) -> UUID? {
        switch node {
        case .leaf(let p): p.id
        case .split(_, _, _, let l, _): firstLeafId(in: l)
        }
    }

    private static func containing(node: PaneNode, paneId: UUID) -> Bool {
        switch node {
        case .leaf(let p): return p.id == paneId
        case .split(_, _, _, let l, let r):
            return containing(node: l, paneId: paneId)
                || containing(node: r, paneId: paneId)
        }
    }

    private static func splitting(
        node: PaneNode, paneId: UUID,
        direction: SplitDirection, newPane: Pane, putNewOn side: Side
    ) -> PaneNode {
        switch node {
        case .leaf(let pane) where pane.id == paneId:
            let newLeaf: PaneNode = .leaf(newPane)
            let existingLeaf: PaneNode = .leaf(pane)
            return side == .right
                ? .split(id: UUID(), direction: direction, ratio: 0.5, left: existingLeaf, right: newLeaf)
                : .split(id: UUID(), direction: direction, ratio: 0.5, left: newLeaf, right: existingLeaf)
        case .leaf:
            return node
        case .split(let id, let dir, let ratio, let l, let r):
            return .split(
                id: id, direction: dir, ratio: ratio,
                left: splitting(node: l, paneId: paneId, direction: direction, newPane: newPane, putNewOn: side),
                right: splitting(node: r, paneId: paneId, direction: direction, newPane: newPane, putNewOn: side)
            )
        }
    }

    private static func updating(node: PaneNode, transform: (Pane) -> Pane) -> PaneNode {
        switch node {
        case .leaf(let p):
            return .leaf(transform(p))
        case .split(let id, let dir, let ratio, let l, let r):
            return .split(
                id: id, direction: dir, ratio: ratio,
                left: updating(node: l, transform: transform),
                right: updating(node: r, transform: transform)
            )
        }
    }

    private static func settingRatio(node: PaneNode, splitId: UUID, ratio: Double) -> PaneNode {
        switch node {
        case .leaf:
            return node
        case .split(let id, let dir, let oldRatio, let l, let r):
            if id == splitId {
                return .split(id: id, direction: dir, ratio: ratio, left: l, right: r)
            }
            return .split(
                id: id, direction: dir, ratio: oldRatio,
                left: settingRatio(node: l, splitId: splitId, ratio: ratio),
                right: settingRatio(node: r, splitId: splitId, ratio: ratio)
            )
        }
    }

    private static func removing(node: PaneNode, paneId: UUID) -> PaneNode? {
        switch node {
        case .leaf(let p) where p.id == paneId: return nil
        case .leaf: return node
        case .split(let id, let dir, let ratio, let l, let r):
            let lAfter = removing(node: l, paneId: paneId)
            let rAfter = removing(node: r, paneId: paneId)
            switch (lAfter, rAfter) {
            case (nil, nil): return nil
            case (nil, let only?): return only
            case (let only?, nil): return only
            case (let l?, let r?): return .split(id: id, direction: dir, ratio: ratio, left: l, right: r)
            }
        }
    }
}

// MARK: - PaneTree Codable

extension PaneTree: Codable {
    enum CodingKeys: String, CodingKey { case root, focusedPaneId, isEmpty }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let root = try c.decode(PaneNode.self, forKey: .root)
        self.init(root)
        let focused = try c.decodeIfPresent(UUID.self, forKey: .focusedPaneId)
        if let focused, allPaneIds.contains(focused) {
            self.focus(paneId: focused)
        }
        // Plan 3 §A.9: missing key is the legacy v1 case (no empty
        // workspace concept), so decoding defaults to non-empty.
        self.isEmpty = (try c.decodeIfPresent(Bool.self, forKey: .isEmpty)) ?? false
        if isEmpty { focusedPaneId = nil }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(root, forKey: .root)
        try c.encode(focusedPaneId, forKey: .focusedPaneId)
        if isEmpty { try c.encode(true, forKey: .isEmpty) }
    }
}

extension PaneNode: Codable {
    enum CodingKeys: String, CodingKey { case kind, pane, id, direction, ratio, left, right }
    enum Kind: String, Codable { case leaf, split }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        switch kind {
        case .leaf:
            self = .leaf(try c.decode(Pane.self, forKey: .pane))
        case .split:
            // Legacy workspace.json files (written before split nodes had
            // ids) have no `id` field. Synthesize a fresh UUID so they
            // load without migration; the user sees no behavior change
            // because legacy ratio is always 0.5 anyway.
            self = .split(
                id: try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
                direction: try c.decode(SplitDirection.self, forKey: .direction),
                ratio: try c.decode(Double.self, forKey: .ratio),
                left: try c.decode(PaneNode.self, forKey: .left),
                right: try c.decode(PaneNode.self, forKey: .right)
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .leaf(let p):
            try c.encode(Kind.leaf, forKey: .kind)
            try c.encode(p, forKey: .pane)
        case .split(let id, let dir, let ratio, let l, let r):
            try c.encode(Kind.split, forKey: .kind)
            try c.encode(id, forKey: .id)
            try c.encode(dir, forKey: .direction)
            try c.encode(ratio, forKey: .ratio)
            try c.encode(l, forKey: .left)
            try c.encode(r, forKey: .right)
        }
    }
}
