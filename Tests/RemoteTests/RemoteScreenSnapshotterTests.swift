import XCTest
@testable import Nusto

final class RemoteScreenSnapshotterTests: XCTestCase {
    @MainActor
    func testVTSnapshotPreservesControlSequencesAndCursorState() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000043")!
        let vt = "\u{1B}[2Jhello\u{1B}[5;7H"
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: "hello",
            vtScreenText: vt,
            gridSize: (cols: 80, rows: 24)
        )
        let snapshotter = RemoteScreenSnapshotter()
        let sessionId = RemoteSessionRegistry.sessionId(for: paneId)

        let first = await snapshotter.makeSnapshot(
            sessionId: sessionId,
            handle: handle,
            mode: .vtScreenReplace
        )
        let duplicate = await snapshotter.makeSnapshot(
            sessionId: sessionId,
            handle: handle,
            mode: .vtScreenReplace
        )

        XCTAssertEqual(
            first,
            .screenReplace(RemoteSessionScreenReplace(
                sessionId: sessionId,
                seq: 1,
                format: .vt,
                data: vt,
                cols: 80,
                rows: 24
            ))
        )
        XCTAssertNil(duplicate)
    }

    func testUnchangedRawScreenSkipsNormalizer() async {
        let spy = LockedNormalizerSpy()
        let processor = RemoteSnapshotProcessor(normalize: spy.normalize)

        _ = await processor.process(
            sessionId: "pane_a",
            mode: .plainScreenReplace,
            raw: "same",
            grid: nil,
            force: false
        )
        _ = await processor.process(
            sessionId: "pane_a",
            mode: .plainScreenReplace,
            raw: "same",
            grid: nil,
            force: false
        )

        XCTAssertEqual(spy.callCount, 1)
    }

    func testDifferentRawWithSameNormalizedOutputDoesNotAdvanceSequence() async {
        let processor = RemoteSnapshotProcessor(normalize: { _ in "stable" })

        let first = await processor.process(
            sessionId: "pane_a",
            mode: .plainScreenReplace,
            raw: "a",
            grid: nil,
            force: false
        )
        let second = await processor.process(
            sessionId: "pane_a",
            mode: .plainScreenReplace,
            raw: "b",
            grid: nil,
            force: false
        )
        let forced = await processor.process(
            sessionId: "pane_a",
            mode: .plainScreenReplace,
            raw: "b",
            grid: nil,
            force: true
        )

        XCTAssertEqual(first?.sequence, 1)
        XCTAssertNil(second)
        XCTAssertEqual(forced?.sequence, 2)
    }

    func testProcessorRejectsOversizedPayloadsWithoutAdvancingSequence() async {
        let processor = RemoteSnapshotProcessor()

        let oversizedAppend = await processor.process(
            sessionId: "pane_append",
            mode: .plainAppend,
            raw: String(repeating: "x", count: RemoteScreenSnapshotter.plainAppendTextLimit + 1),
            grid: nil,
            force: false
        )
        let validAppend = await processor.process(
            sessionId: "pane_append",
            mode: .plainAppend,
            raw: "valid",
            grid: nil,
            force: false
        )
        let oversizedReplace = await processor.process(
            sessionId: "pane_replace",
            mode: .plainScreenReplace,
            raw: String(repeating: "x", count: RemoteScreenSnapshotter.screenReplaceDataLimit + 1),
            grid: nil,
            force: false
        )
        let validReplace = await processor.process(
            sessionId: "pane_replace",
            mode: .plainScreenReplace,
            raw: "valid",
            grid: nil,
            force: false
        )

        XCTAssertNil(oversizedAppend)
        XCTAssertEqual(validAppend?.sequence, 1)
        XCTAssertNil(oversizedReplace)
        XCTAssertEqual(validReplace?.sequence, 1)
    }

    func testProcessorTracksSequencesPerPublishMode() async {
        let processor = RemoteSnapshotProcessor()

        let firstAppend = await processor.process(
            sessionId: "pane_a",
            mode: .plainAppend,
            raw: "append one",
            grid: nil,
            force: false
        )
        let firstReplace = await processor.process(
            sessionId: "pane_a",
            mode: .plainScreenReplace,
            raw: "replace one",
            grid: nil,
            force: false
        )
        let secondAppend = await processor.process(
            sessionId: "pane_a",
            mode: .plainAppend,
            raw: "append two",
            grid: nil,
            force: false
        )

        XCTAssertEqual(firstAppend?.sequence, 1)
        XCTAssertEqual(firstReplace?.sequence, 1)
        XCTAssertEqual(secondAppend?.sequence, 2)
    }

    func testProcessorSharesSequenceAcrossScreenReplaceFormats() async {
        let processor = RemoteSnapshotProcessor()

        let plain = await processor.process(
            sessionId: "pane_a",
            mode: .plainScreenReplace,
            raw: "plain",
            grid: nil,
            force: false
        )
        let vt = await processor.process(
            sessionId: "pane_a",
            mode: .vtScreenReplace,
            raw: "\u{1B}[2Jvt",
            grid: nil,
            force: false
        )

        XCTAssertEqual(plain?.sequence, 1)
        XCTAssertEqual(vt?.sequence, 2)
    }

    func testProcessorPruneRemovesAllClosedPaneCacheEntries() async {
        let processor = RemoteSnapshotProcessor()

        _ = await processor.process(
            sessionId: "pane_closed",
            mode: .plainAppend,
            raw: "append",
            grid: nil,
            force: false
        )
        _ = await processor.process(
            sessionId: "pane_closed",
            mode: .plainScreenReplace,
            raw: "replace",
            grid: nil,
            force: false
        )
        let populatedCacheCount = await processor.cacheEntryCount
        XCTAssertEqual(populatedCacheCount, 2)

        await processor.prune(activeSessionIds: [])

        let prunedCacheCount = await processor.cacheEntryCount
        XCTAssertEqual(prunedCacheCount, 0)
        let reopened = await processor.process(
            sessionId: "pane_closed",
            mode: .plainScreenReplace,
            raw: "replace",
            grid: nil,
            force: false
        )
        XCTAssertEqual(reopened?.sequence, 1)
    }

    @MainActor
    func testPlainAppendModeEmitsExistingAppendShapeForChangedText() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000044")!
        var text = "first"
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: text
        )
        let snapshotter = RemoteScreenSnapshotter()

        let first = await snapshotter.makeSnapshot(
            sessionId: "pane_\(paneId.uuidString.lowercased())",
            handle: handle,
            mode: .plainAppend
        )
        let duplicate = await snapshotter.makeSnapshot(
            sessionId: "pane_\(paneId.uuidString.lowercased())",
            handle: handle,
            mode: .plainAppend
        )

        text = "second"
        let changedHandle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: text
        )
        let second = await snapshotter.makeSnapshot(
            sessionId: "pane_\(paneId.uuidString.lowercased())",
            handle: changedHandle,
            mode: .plainAppend
        )

        XCTAssertEqual(
            first,
            .plainAppend(RemoteSessionOutputAppend(
                sessionId: "pane_\(paneId.uuidString.lowercased())",
                seq: 1,
                stream: "system",
                text: "first",
                style: "plain"
            ))
        )
        XCTAssertNil(duplicate)
        XCTAssertEqual(
            second,
            .plainAppend(RemoteSessionOutputAppend(
                sessionId: "pane_\(paneId.uuidString.lowercased())",
                seq: 2,
                stream: "system",
                text: "second",
                style: "plain"
            ))
        )
    }

    @MainActor
    func testPlainScreenReplaceModeEmitsNormalizedPlainSnapshotAndDedupes() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000044")!
        let sessionId = "pane_\(paneId.uuidString.lowercased())"
        // Trailing whitespace + trailing blank line — the normalizer strips
        // trailing spaces (they otherwise mask resize-induced double-wrap)
        // but preserves the trailing blank line as a single newline.
        let screen = "red  \n"
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: screen,
            gridSize: (cols: 80, rows: 24)
        )
        let snapshotter = RemoteScreenSnapshotter()

        let first = await snapshotter.makeSnapshot(sessionId: sessionId, handle: handle, mode: .plainScreenReplace)
        let duplicate = await snapshotter.makeSnapshot(sessionId: sessionId, handle: handle, mode: .plainScreenReplace)

        XCTAssertEqual(
            first,
            .screenReplace(RemoteSessionScreenReplace(
                sessionId: sessionId,
                seq: 1,
                format: .plain,
                data: "red\n",
                cols: 80,
                rows: 24
            ))
        )
        XCTAssertNil(duplicate)
    }

    @MainActor
    func testPlainScreenReplaceModeSkipsEmptySnapshots() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000044")!
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: ""
        )
        let snapshotter = RemoteScreenSnapshotter()

        let snapshot = await snapshotter.makeSnapshot(
            sessionId: "pane_\(paneId.uuidString.lowercased())",
            handle: handle,
            mode: .plainScreenReplace
        )

        XCTAssertNil(snapshot)
    }

    @MainActor
    func testPlainAppendModeSkipsTextBeyondRemoteProtocolLimit() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000044")!
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: String(repeating: "x", count: RemoteScreenSnapshotter.plainAppendTextLimit + 1)
        )
        let snapshotter = RemoteScreenSnapshotter()

        let snapshot = await snapshotter.makeSnapshot(
            sessionId: "pane_\(paneId.uuidString.lowercased())",
            handle: handle,
            mode: .plainAppend
        )

        XCTAssertNil(snapshot)
    }

    @MainActor
    func testPlainScreenReplaceModeSkipsDataBeyondRemoteProtocolLimit() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000044")!
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: String(repeating: "x", count: RemoteScreenSnapshotter.screenReplaceDataLimit + 1)
        )
        let snapshotter = RemoteScreenSnapshotter()

        let snapshot = await snapshotter.makeSnapshot(
            sessionId: "pane_\(paneId.uuidString.lowercased())",
            handle: handle,
            mode: .plainScreenReplace
        )

        XCTAssertNil(snapshot)
    }

    @MainActor
    func testScreenReplaceUsesScreenTextWith500LineCap() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000088")!
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: "should be ignored",
            screenText: "scrollback\nline\ndata"
        )
        let snapshotter = RemoteScreenSnapshotter()

        let snap = await snapshotter.makeSnapshot(
            sessionId: "pane_\(paneId.uuidString.lowercased())",
            handle: handle,
            mode: .plainScreenReplace
        )

        if case .screenReplace(let payload) = snap {
            XCTAssertEqual(payload.data, "scrollback\nline\ndata")
            XCTAssertEqual(payload.format, .plain)
        } else {
            XCTFail("expected screenReplace, got \(String(describing: snap))")
        }
    }

    @MainActor
    func testScreenReplaceRejectsPayloadOver512KB() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000089")!
        let big = String(repeating: "x", count: 524_289)
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: "",
            screenText: big
        )
        let snapshotter = RemoteScreenSnapshotter()

        let snapshot = await snapshotter.makeSnapshot(
            sessionId: "pane_\(paneId.uuidString.lowercased())",
            handle: handle,
            mode: .plainScreenReplace
        )

        XCTAssertNil(snapshot)
    }

    @MainActor
    func testForceTrueReturnsSnapshotEvenWhenContentUnchanged() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!
        let sessionId = "pane_\(paneId.uuidString.lowercased())"
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: "stable text"
        )
        let snapshotter = RemoteScreenSnapshotter()

        let first = await snapshotter.makeSnapshot(sessionId: sessionId, handle: handle, mode: .plainScreenReplace)
        let dedupedNil = await snapshotter.makeSnapshot(sessionId: sessionId, handle: handle, mode: .plainScreenReplace)
        let forced = await snapshotter.makeSnapshot(sessionId: sessionId, handle: handle, mode: .plainScreenReplace, force: true)

        XCTAssertNotNil(first)
        XCTAssertNil(dedupedNil)

        if case .screenReplace(let payload) = forced {
            XCTAssertEqual(payload.data, "stable text")
            XCTAssertEqual(payload.seq, 2, "force=true must still bump seq")
        } else {
            XCTFail("expected screenReplace from forced snapshot, got \(String(describing: forced))")
        }
    }

    @MainActor
    func testSnapshotterTracksSequencesPerSessionAndPrunesClosedSessions() async {
        let firstPane = UUID(uuidString: "00000000-0000-0000-0000-000000000044")!
        let secondPane = UUID(uuidString: "00000000-0000-0000-0000-000000000055")!
        let firstSessionId = "pane_\(firstPane.uuidString.lowercased())"
        let secondSessionId = "pane_\(secondPane.uuidString.lowercased())"
        let snapshotter = RemoteScreenSnapshotter()

        let firstHandle = RemoteTerminalHandle.fake(
            paneId: firstPane,
            title: "Claude",
            foregroundPID: 1,
            visibleText: "one"
        )
        let secondHandle = RemoteTerminalHandle.fake(
            paneId: secondPane,
            title: "Codex",
            foregroundPID: 2,
            visibleText: "two"
        )

        let firstSnapshot = await snapshotter.makeSnapshot(
            sessionId: firstSessionId,
            handle: firstHandle,
            mode: .plainScreenReplace
        )
        XCTAssertEqual(
            firstSnapshot,
            .screenReplace(RemoteSessionScreenReplace(
                sessionId: firstSessionId,
                seq: 1,
                format: .plain,
                data: "one",
                cols: nil,
                rows: nil
            ))
        )
        let secondSnapshot = await snapshotter.makeSnapshot(
            sessionId: secondSessionId,
            handle: secondHandle,
            mode: .plainScreenReplace
        )
        XCTAssertEqual(
            secondSnapshot,
            .screenReplace(RemoteSessionScreenReplace(
                sessionId: secondSessionId,
                seq: 1,
                format: .plain,
                data: "two",
                cols: nil,
                rows: nil
            ))
        )

        await snapshotter.prune(activeSessionIds: [secondSessionId])

        let reopenedSnapshot = await snapshotter.makeSnapshot(
            sessionId: firstSessionId,
            handle: firstHandle,
            mode: .plainScreenReplace
        )
        XCTAssertEqual(
            reopenedSnapshot,
            .screenReplace(RemoteSessionScreenReplace(
                sessionId: firstSessionId,
                seq: 1,
                format: .plain,
                data: "one",
                cols: nil,
                rows: nil
            ))
        )
    }

    @MainActor
    func testScreenReplaceForwardsCurrentGridSizeWhenAvailable() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-0000000000C0")!
        let sessionId = "pane_\(paneId.uuidString.lowercased())"
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: "hello",
            gridSize: (cols: 132, rows: 40)
        )
        let snapshotter = RemoteScreenSnapshotter()

        let snap = await snapshotter.makeSnapshot(sessionId: sessionId, handle: handle, mode: .plainScreenReplace)

        guard case .screenReplace(let payload) = snap else {
            XCTFail("expected screenReplace, got \(String(describing: snap))")
            return
        }
        XCTAssertEqual(payload.cols, 132)
        XCTAssertEqual(payload.rows, 40)
    }

    @MainActor
    func testNormalizeScrollbackCollapsesBlankRunsAndDedupesDoubleWrappedBlocks() {
        // Simulate the production artefact: 5 blank lines + "old-wrap" copy
        // of three lines, then the same three lines again at new wrap. The
        // normalizer should drop the blank pad and one of the duplicated
        // blocks.
        let raw = [
            "Update(Sources/Sidebar/PaneSubItemRow.swift)",
            "+ struct PaneSubItemRow: View",
            "+ }",
            "",
            "",
            "",
            "",
            "",
            "Update(Sources/Sidebar/PaneSubItemRow.swift)",
            "+ struct PaneSubItemRow: View",
            "+ }",
            "Update(Sources/Sidebar/PaneSubItemRow.swift)",
            "+ struct PaneSubItemRow: View",
            "+ }",
            "footer"
        ].joined(separator: "\n")

        let out = RemoteScreenSnapshotter.normalizeScrollback(raw)
        let outLines = out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        XCTAssertEqual(
            outLines,
            [
                "Update(Sources/Sidebar/PaneSubItemRow.swift)",
                "+ struct PaneSubItemRow: View",
                "+ }",
                "",
                "Update(Sources/Sidebar/PaneSubItemRow.swift)",
                "+ struct PaneSubItemRow: View",
                "+ }",
                "footer"
            ]
        )
    }

    @MainActor
    func testNormalizeScrollbackStripsTrailingWhitespacePadding() {
        let raw = "alpha   \nbeta\t\ngamma"
        let out = RemoteScreenSnapshotter.normalizeScrollback(raw)
        XCTAssertEqual(out, "alpha\nbeta\ngamma")
    }
}

private extension RemoteScreenSnapshot {
    var sequence: Int {
        switch self {
        case .plainAppend(let payload): payload.seq
        case .screenReplace(let payload): payload.seq
        }
    }
}

private final class LockedNormalizerSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    var callCount: Int {
        lock.withLock { calls }
    }

    func normalize(_ value: String) -> String {
        lock.withLock { calls += 1 }
        return value
    }
}
