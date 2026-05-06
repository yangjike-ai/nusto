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

/// Owns the drag session begun when the user mouses-down on a non-empty
/// terminal selection and drags. Carries the selection as plain text
/// (sufficient for drops on Slack / Mail / browser inputs / Notes / etc.).
/// File-promise providers (Finder drops) are deferred to a follow-up.
final class PaneTextDragSource: NSObject, NSDraggingSource {
    let selectionText: String

    init(selectionText: String) {
        self.selectionText = selectionText
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    /// Build the dragging item carrying the text. Caller positions the
    /// drag image at the mouse-down point.
    func makeDraggingItem(at origin: NSPoint) -> NSDraggingItem {
        let pb = NSPasteboardItem()
        pb.setString(selectionText, forType: .string)
        let item = NSDraggingItem(pasteboardWriter: pb)
        // Empty drag image — macOS will use its system default once a
        // drop target highlights. Position the rect at the drag origin.
        item.setDraggingFrame(
            NSRect(origin: origin, size: NSSize(width: 0, height: 0)),
            contents: NSImage()
        )
        return item
    }
}
