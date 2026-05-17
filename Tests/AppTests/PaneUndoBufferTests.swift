// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

@MainActor
final class PaneUndoBufferTests: XCTestCase {

    func test_captureSingle_thenPopForRestore_yieldsSnapshot() async {
        let buffer = PaneUndoBuffer(onFinalize: { _ in })
        let snap = makeSnapshot()
        buffer.captureSingle(snap)
        let popped = buffer.popForRestore()
        guard case .single(let restored) = popped else {
            XCTFail("expected .single")
            return
        }
        XCTAssertEqual(restored.paneId, snap.paneId)
    }

    func test_secondCaptureFinalizesFirst() async {
        var finalized: [PaneUndoBuffer.Slot] = []
        let buffer = PaneUndoBuffer(onFinalize: { finalized.append($0) })
        let snap1 = makeSnapshot()
        let snap2 = makeSnapshot()
        buffer.captureSingle(snap1)
        buffer.captureSingle(snap2)
        XCTAssertEqual(finalized.count, 1, "first snapshot should have been finalized")
        guard case .single(let f) = finalized[0] else {
            XCTFail("expected .single in finalized slot")
            return
        }
        XCTAssertEqual(f.paneId, snap1.paneId)
    }

    func test_captureBatch_thenPop_returnsAll() async {
        let buffer = PaneUndoBuffer(onFinalize: { _ in })
        let snaps = [makeSnapshot(), makeSnapshot(), makeSnapshot()]
        buffer.captureBatch(snaps)
        guard case .batch(let popped) = buffer.popForRestore() else {
            XCTFail("expected .batch")
            return
        }
        XCTAssertEqual(popped.map { $0.paneId }, snaps.map { $0.paneId })
    }

    func test_emptyBatchIsIgnored() async {
        var calls = 0
        let buffer = PaneUndoBuffer(onFinalize: { _ in calls += 1 })
        buffer.captureBatch([])
        XCTAssertNil(buffer.popForRestore())
        XCTAssertEqual(calls, 0)
    }

    func test_popClearsSlot() async {
        let buffer = PaneUndoBuffer(onFinalize: { _ in })
        buffer.captureSingle(makeSnapshot())
        _ = buffer.popForRestore()
        XCTAssertNil(buffer.popForRestore())
    }

    private func makeSnapshot() -> PaneUndoSnapshot {
        PaneUndoSnapshot(
            paneId: UUID(),
            workspaceId: UUID(),
            tabId: UUID(),
            pane: Pane(kind: .terminal, title: "test"),
            parentSplit: nil,
            siblingFingerprintLeafId: nil,
            capturedAt: Date()
        )
    }
}
