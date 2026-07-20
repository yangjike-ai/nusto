// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// In-app drag type for top-bar tab reorder (spec P4.1). Declared in
    /// `Resources/Info.plist` under `UTExportedTypeDeclarations`.
    ///
    /// Deliberately NOT a String: the sidebar's `DropGap` accepts any
    /// String payload (SidebarShell.swift) and `GhosttyTerminalView`
    /// pastes `.string` drops into the PTY — a String payload would
    /// light up sidebar gaps mid-drag and paste a UUID into the shell
    /// on a terminal drop.
    static let nustoTab = UTType(exportedAs: "app.nusto.tab")
}

/// Payload carried by a tab-cell drag: just the tab's id. The receiving
/// insertion gap resolves it back to an index at drop time (the bar
/// does not live-shuffle, so indices stay stable for the drag's
/// duration).
struct TabDragPayload: Codable, Transferable {
    let tabId: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .nustoTab)
    }
}
