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

    init(_ root: PaneNode) {
        self.root = root
        self.focusedPaneId = Self.firstLeafId(in: root)
    }

    var leafCount: Int { Self.count(in: root) }
    var allPaneIds: [UUID] { Self.allIds(in: root) }
    var allPanes: [Pane] { Self.allLeaves(in: root) }

    private static func allLeaves(in node: PaneNode) -> [Pane] {
        switch node {
        case .leaf(let p): return [p]
        case .split(_, _, _, let l, let r): return allLeaves(in: l) + allLeaves(in: r)
        }
    }

    mutating func splitRight(of paneId: UUID, with newPane: Pane) {
        root = Self.splitting(
            node: root, paneId: paneId,
            direction: .vertical, newPane: newPane, putNewOn: .right
        )
        focusedPaneId = newPane.id
    }

    mutating func splitDown(of paneId: UUID, with newPane: Pane) {
        root = Self.splitting(
            node: root, paneId: paneId,
            direction: .horizontal, newPane: newPane, putNewOn: .right
        )
        focusedPaneId = newPane.id
    }

    mutating func splitLeft(of paneId: UUID, with newPane: Pane) {
        root = Self.splitting(
            node: root, paneId: paneId,
            direction: .vertical, newPane: newPane, putNewOn: .left
        )
        focusedPaneId = newPane.id
    }

    mutating func splitUp(of paneId: UUID, with newPane: Pane) {
        root = Self.splitting(
            node: root, paneId: paneId,
            direction: .horizontal, newPane: newPane, putNewOn: .left
        )
        focusedPaneId = newPane.id
    }

    mutating func close(paneId: UUID) {
        if let collapsed = Self.removing(node: root, paneId: paneId) {
            root = collapsed
            if focusedPaneId == paneId {
                focusedPaneId = Self.firstLeafId(in: root)
            }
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
    enum CodingKeys: String, CodingKey { case root, focusedPaneId }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let root = try c.decode(PaneNode.self, forKey: .root)
        self.init(root)
        let focused = try c.decodeIfPresent(UUID.self, forKey: .focusedPaneId)
        if let focused, allPaneIds.contains(focused) {
            self.focus(paneId: focused)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(root, forKey: .root)
        try c.encode(focusedPaneId, forKey: .focusedPaneId)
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
