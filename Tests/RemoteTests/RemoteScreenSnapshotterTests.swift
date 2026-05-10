import XCTest
@testable import Nusto

final class RemoteScreenSnapshotterTests: XCTestCase {
    @MainActor
    func testPlainAppendModeEmitsExistingAppendShapeForChangedText() {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000044")!
        var text = "first"
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: text
        )
        let snapshotter = RemoteScreenSnapshotter()

        let first = snapshotter.makeSnapshot(
            sessionId: "pane_\(paneId.uuidString.lowercased())",
            handle: handle,
            mode: .plainAppend
        )
        let duplicate = snapshotter.makeSnapshot(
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
        let second = snapshotter.makeSnapshot(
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
    func testPlainScreenReplaceModeEmitsNormalizedPlainSnapshotAndDedupes() {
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

        let first = snapshotter.makeSnapshot(sessionId: sessionId, handle: handle, mode: .plainScreenReplace)
        let duplicate = snapshotter.makeSnapshot(sessionId: sessionId, handle: handle, mode: .plainScreenReplace)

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
    func testPlainScreenReplaceModeSkipsEmptySnapshots() {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000044")!
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: ""
        )
        let snapshotter = RemoteScreenSnapshotter()

        XCTAssertNil(snapshotter.makeSnapshot(
            sessionId: "pane_\(paneId.uuidString.lowercased())",
            handle: handle,
            mode: .plainScreenReplace
        ))
    }

    @MainActor
    func testPlainAppendModeSkipsTextBeyondRemoteProtocolLimit() {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000044")!
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: String(repeating: "x", count: RemoteScreenSnapshotter.plainAppendTextLimit + 1)
        )
        let snapshotter = RemoteScreenSnapshotter()

        XCTAssertNil(snapshotter.makeSnapshot(
            sessionId: "pane_\(paneId.uuidString.lowercased())",
            handle: handle,
            mode: .plainAppend
        ))
    }

    @MainActor
    func testPlainScreenReplaceModeSkipsDataBeyondRemoteProtocolLimit() {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000044")!
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: String(repeating: "x", count: RemoteScreenSnapshotter.screenReplaceDataLimit + 1)
        )
        let snapshotter = RemoteScreenSnapshotter()

        XCTAssertNil(snapshotter.makeSnapshot(
            sessionId: "pane_\(paneId.uuidString.lowercased())",
            handle: handle,
            mode: .plainScreenReplace
        ))
    }

    @MainActor
    func testScreenReplaceUsesScreenTextWith500LineCap() {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000088")!
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: "should be ignored",
            screenText: "scrollback\nline\ndata"
        )
        let snapshotter = RemoteScreenSnapshotter()

        let snap = snapshotter.makeSnapshot(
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
    func testScreenReplaceRejectsPayloadOver512KB() {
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

        XCTAssertNil(snapshotter.makeSnapshot(
            sessionId: "pane_\(paneId.uuidString.lowercased())",
            handle: handle,
            mode: .plainScreenReplace
        ))
    }

    @MainActor
    func testForceTrueReturnsSnapshotEvenWhenContentUnchanged() {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!
        let sessionId = "pane_\(paneId.uuidString.lowercased())"
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: "stable text"
        )
        let snapshotter = RemoteScreenSnapshotter()

        let first = snapshotter.makeSnapshot(sessionId: sessionId, handle: handle, mode: .plainScreenReplace)
        let dedupedNil = snapshotter.makeSnapshot(sessionId: sessionId, handle: handle, mode: .plainScreenReplace)
        let forced = snapshotter.makeSnapshot(sessionId: sessionId, handle: handle, mode: .plainScreenReplace, force: true)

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
    func testSnapshotterTracksSequencesPerSessionAndPrunesClosedSessions() {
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

        XCTAssertEqual(
            snapshotter.makeSnapshot(sessionId: firstSessionId, handle: firstHandle, mode: .plainScreenReplace),
            .screenReplace(RemoteSessionScreenReplace(
                sessionId: firstSessionId,
                seq: 1,
                format: .plain,
                data: "one",
                cols: nil,
                rows: nil
            ))
        )
        XCTAssertEqual(
            snapshotter.makeSnapshot(sessionId: secondSessionId, handle: secondHandle, mode: .plainScreenReplace),
            .screenReplace(RemoteSessionScreenReplace(
                sessionId: secondSessionId,
                seq: 1,
                format: .plain,
                data: "two",
                cols: nil,
                rows: nil
            ))
        )

        snapshotter.prune(activeSessionIds: [secondSessionId])

        XCTAssertEqual(
            snapshotter.makeSnapshot(sessionId: firstSessionId, handle: firstHandle, mode: .plainScreenReplace),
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
    func testScreenReplaceForwardsCurrentGridSizeWhenAvailable() {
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

        let snap = snapshotter.makeSnapshot(sessionId: sessionId, handle: handle, mode: .plainScreenReplace)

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
