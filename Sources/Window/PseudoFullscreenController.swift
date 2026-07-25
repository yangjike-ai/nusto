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

import AppKit

struct PseudoFullscreenState {
    private(set) var savedFrame: NSRect?

    init(savedFrame: NSRect? = nil) {
        self.savedFrame = savedFrame
    }

    var isExpanded: Bool { savedFrame != nil }

    mutating func nextFrame(current: NSRect, visibleFrame: NSRect, fallbackFrame: NSRect) -> NSRect {
        if let savedFrame {
            self.savedFrame = nil
            return savedFrame.isEmpty ? fallbackFrame : savedFrame
        }
        savedFrame = current
        return visibleFrame
    }
}

struct PseudoFullscreenTitlebarHitTest {
    var contentBounds: NSRect
    var contentLayoutRect: NSRect
    var excludedFrames: [NSRect]

    func containsTitlebarPoint(_ point: NSPoint) -> Bool {
        guard contentBounds.contains(point) else { return false }
        if excludedFrames.contains(where: { $0.contains(point) }) {
            return false
        }
        return point.y >= contentLayoutRect.maxY && point.y <= contentBounds.maxY
    }
}
