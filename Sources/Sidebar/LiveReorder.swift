// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import CoreGraphics

/// Live drag-reorder state (ghostty-style), shared by the sidebar's
/// vertical drag interactions: the dragged row follows the cursor while
/// siblings slide aside to open the landing slot. Model order is
/// untouched until the drop commits. Modeled after the tab bar's private
/// `TabDragReorderState` (`WorkspaceTabBar`), generalized over the row id
/// so pane sub-rows (and later tab/workspace rows) can reuse it.
struct LiveReorderState<ID: Hashable>: Equatable {
    let draggedId: ID
    let fromIndex: Int
    var translation: CGFloat
    var target: Int
}

/// Pure geometry for vertical live-reorder, mirroring the tab bar's
/// horizontal `dragTargetIndex` / `liveDragCellOffset`. Rows are modeled
/// as equal-height slots (`rowHeight`); pane sub-rows are a uniform 20pt,
/// so an even grid is exact there.
enum LiveReorder {

    /// Final (post-removal) index a live-dragged row would land at: which
    /// slot the dragged row's center is currently over, clamped to the
    /// valid range. Floor (not round) so no-translation maps back to the
    /// origin exactly; the target advances once the center crosses half
    /// of a neighbour row.
    static func dragTargetIndex(translation: CGFloat, rowHeight: CGFloat, fromIndex: Int, itemCount: Int) -> Int {
        guard rowHeight > 0, itemCount > 0 else { return fromIndex }
        let fromCenter = (CGFloat(fromIndex) + 0.5) * rowHeight
        let raw = Int(((fromCenter + translation) / rowHeight).rounded(.down))
        return min(max(raw, 0), itemCount - 1)
    }

    /// y-offset for the row at `index` during a live drag: the dragged
    /// row follows the cursor; siblings between the origin and the target
    /// index slide one row-height aside to open the landing hole. Rows
    /// render unshifted when there is no drag in flight.
    static func liveReorderCellOffset<ID: Hashable>(index: Int, state: LiveReorderState<ID>?, rowHeight: CGFloat) -> CGFloat {
        guard let state else { return 0 }
        if index == state.fromIndex { return state.translation }
        if state.fromIndex < state.target, index > state.fromIndex, index <= state.target { return -rowHeight }
        if state.fromIndex > state.target, index < state.fromIndex, index >= state.target { return rowHeight }
        return 0
    }

    /// Cumulative-row-height variant of `dragTargetIndex` for stacks of
    /// UNEQUAL rows (tab rows: slim inactive vs. tall active block;
    /// workspace cards: collapsed vs. expanded). `rowHeights` are per-row
    /// pitches — row height plus any spacing that follows it — so the
    /// band model stays exact for spaced stacks (a LazyVStack's inter-row
    /// gap belongs to the band above it). The dragged row's center is
    /// mapped into the band it currently overlaps; reduces to the
    /// equal-grid version when all pitches are identical.
    static func dragTargetIndex(translation: CGFloat, rowHeights: [CGFloat], fromIndex: Int) -> Int {
        guard rowHeights.indices.contains(fromIndex) else { return fromIndex }
        var top: CGFloat = 0
        var fromCenter: CGFloat = 0
        var tops = [CGFloat](repeating: 0, count: rowHeights.count)
        for i in rowHeights.indices {
            tops[i] = top
            if i == fromIndex { fromCenter = top + rowHeights[i] / 2 }
            top += rowHeights[i]
        }
        let center = fromCenter + translation
        var target = 0
        for i in rowHeights.indices where center >= tops[i] { target = i }
        return target
    }

    /// Cumulative-row-height variant of `liveReorderCellOffset`: the
    /// dragged row follows the cursor; siblings between the origin and
    /// the target slide aside by the DRAGGED row's pitch (its slot size),
    /// not by their own height, opening the landing hole.
    static func liveReorderCellOffset<ID: Hashable>(index: Int, state: LiveReorderState<ID>?, rowHeights: [CGFloat]) -> CGFloat {
        guard let state, rowHeights.indices.contains(state.fromIndex) else { return 0 }
        if index == state.fromIndex { return state.translation }
        let slot = rowHeights[state.fromIndex]
        if state.fromIndex < state.target, index > state.fromIndex, index <= state.target { return -slot }
        if state.fromIndex > state.target, index < state.fromIndex, index >= state.target { return slot }
        return 0
    }
}
