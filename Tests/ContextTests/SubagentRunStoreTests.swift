// Tests/ContextTests/SubagentRunStoreTests.swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

@MainActor
final class SubagentRunStoreTests: XCTestCase {

    func testIngestDispatch_addsRunningRow() {
        let store = SubagentRunStore()
        store.ingestDispatch(.init(
            id: "t1", subagentType: "general-purpose",
            modelOverride: nil, description: "do x", prompt: "...",
            timestamp: Date()
        ), parentModelLabel: "Opus 4.7")

        XCTAssertEqual(store.runs.count, 1)
        XCTAssertEqual(store.runs[0].status, .running)
        XCTAssertEqual(store.runs[0].modelLabel, "Opus 4.7")
        XCTAssertTrue(store.hasEverHadRuns)
    }

    func testIngestResult_marksRunDone() {
        let store = SubagentRunStore()
        let now = Date()
        store.ingestDispatch(.init(
            id: "t1", subagentType: "general-purpose",
            modelOverride: "opus", description: "do x", prompt: "...",
            timestamp: now
        ), parentModelLabel: "Sonnet 4.6")
        store.ingestResult(.init(id: "t1", isError: false, timestamp: now.addingTimeInterval(59)))

        XCTAssertEqual(store.runs[0].status, .done)
        XCTAssertEqual(store.runs[0].modelLabel, "opus")  // override wins
        XCTAssertEqual(store.runs[0].durationSeconds(), 59)
    }

    func testIngestResult_isErrorTrue_marksFailed() {
        let store = SubagentRunStore()
        store.ingestDispatch(.init(
            id: "t1", subagentType: "x", modelOverride: nil,
            description: "y", prompt: "", timestamp: Date()
        ), parentModelLabel: nil)
        store.ingestResult(.init(id: "t1", isError: true, timestamp: Date()))

        XCTAssertEqual(store.runs[0].status, .failed)
    }

    func testIngestResult_unknownId_isIgnored() {
        let store = SubagentRunStore()
        store.ingestResult(.init(id: "ghost", isError: false, timestamp: Date()))
        XCTAssertEqual(store.runs.count, 0)
    }

    func testReset_clearsAll() {
        let store = SubagentRunStore()
        store.ingestDispatch(.init(
            id: "t1", subagentType: "x", modelOverride: nil,
            description: "y", prompt: "", timestamp: Date()
        ), parentModelLabel: nil)
        store.reset()
        XCTAssertEqual(store.runs.count, 0)
        XCTAssertFalse(store.hasEverHadRuns)
    }

    func testSortOrder_runningFirst_thenNewestCompleted() {
        let store = SubagentRunStore()
        let t0 = Date()
        // Dispatch oldest first (running).
        store.ingestDispatch(.init(id: "running1", subagentType: "x", modelOverride: nil,
            description: "r1", prompt: "", timestamp: t0), parentModelLabel: nil)

        // Then a completed one started later, finished after.
        store.ingestDispatch(.init(id: "done1", subagentType: "x", modelOverride: nil,
            description: "d1", prompt: "", timestamp: t0.addingTimeInterval(10)), parentModelLabel: nil)
        store.ingestResult(.init(id: "done1", isError: false, timestamp: t0.addingTimeInterval(20)))

        // Then another completed one — newest finish time.
        store.ingestDispatch(.init(id: "done2", subagentType: "x", modelOverride: nil,
            description: "d2", prompt: "", timestamp: t0.addingTimeInterval(30)), parentModelLabel: nil)
        store.ingestResult(.init(id: "done2", isError: false, timestamp: t0.addingTimeInterval(40)))

        XCTAssertEqual(store.runs.map(\.id), ["running1", "done2", "done1"])
    }

    func testModelLabelFallback_nilParent_andNoOverride_isDash() {
        let store = SubagentRunStore()
        store.ingestDispatch(.init(
            id: "t1", subagentType: "x", modelOverride: nil,
            description: "y", prompt: "", timestamp: Date()
        ), parentModelLabel: nil)
        XCTAssertEqual(store.runs[0].modelLabel, "—")
    }
}
