import XCTest
@testable import nusto

final class RemoteScreenSnapshotterTests: XCTestCase {
    @MainActor
    func testSnapshotterEmitsOnlyChangedNonEmptySnapshots() {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000044")!
        var text = "first"
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: text
        )
        let snapshotter = RemoteScreenSnapshotter()

        let first = snapshotter.makeSnapshot(sessionId: "pane_\(paneId.uuidString.lowercased())", handle: handle)
        let duplicate = snapshotter.makeSnapshot(sessionId: "pane_\(paneId.uuidString.lowercased())", handle: handle)

        text = "second"
        let changedHandle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: text
        )
        let second = snapshotter.makeSnapshot(sessionId: "pane_\(paneId.uuidString.lowercased())", handle: changedHandle)

        XCTAssertEqual(first?.seq, 1)
        XCTAssertEqual(first?.stream, "system")
        XCTAssertEqual(first?.text, "first")
        XCTAssertNil(duplicate)
        XCTAssertEqual(second?.seq, 2)
        XCTAssertEqual(second?.text, "second")
    }
}
