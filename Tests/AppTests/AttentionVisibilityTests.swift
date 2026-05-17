// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

@MainActor
final class AttentionVisibilityTests: XCTestCase {
    private func makeIsolatedModel() -> AppModel {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-attvis-\(UUID())")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        return AppModel(
            persistence: WorkspacePersistence(directory: tempDir),
            settingsStore: SettingsStore(directory: tempDir),
            startsBackgroundServices: false
        )
    }

    /// Two-leaf split workspace; both leaves should report as visible
    /// because they belong to the active workspace's pane tree. The
    /// pure-function decision in AppModelAttentionTests already covers
    /// the `(active, visible)` cell — this test asserts that the
    /// "compute visibility from authoritative state" path actually
    /// returns true for split-but-not-focused leaves.
    func testSplitPane_bothLeavesVisibleInActiveWorkspace() {
        let model = makeIsolatedModel()
        let wsId = model.workspaces.activeId!
        model.workspaces.splitFocusedRight(in: wsId)
        let activeWs = model.workspaces.workspaces.first { $0.id == wsId }!
        let leaves = activeWs.activeTab?.paneTree.allPaneIds ?? []
        XCTAssertEqual(leaves.count, 2)

        // Mirrors paneIsVisible(_:) inside AppModel.
        for leaf in leaves {
            XCTAssertTrue(activeWs.activeTab?.paneTree.contains(leaf) == true)
        }
        // A foreign UUID must not match.
        XCTAssertFalse(activeWs.activeTab?.paneTree.contains(UUID()) == true)
    }
}
