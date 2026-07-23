// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

@MainActor
final class KimiWireScannerBusyTests: XCTestCase {

    private var tmp: URL!

    override func setUp() {
        super.setUp()
        tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("kimi-busy-tests-\(UUID().uuidString)",
                                    isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tmp)
        tmp = nil
        super.tearDown()
    }

    /// Spin up the scanner with a tmp root + tmp session index so it
    /// doesn't touch the real ~/.kimi-code. We won't call start() — we
    /// just drive processLine via the test seam.
    private func makeScanner(
        _ registry: PaneAIRegistry,
        storeProvider: @escaping (UUID) -> ContextInventoryStore = { _ in ContextInventoryStore() }
    ) -> KimiWireScanner {
        KimiWireScanner(
            rootURL: tmp,
            indexURL: tmp.appendingPathComponent("session_index.jsonl"),
            registry: registry,
            storeProvider: storeProvider,
            configProvider: {
                KimiConfigReader.Defaults(maxContextByModel: ["kimi-code/k3": 1_048_576])
            }
        )
    }

    /// Write a session_index.jsonl mapping session_1 → workDir and return
    /// the wire.jsonl URL the events would come from.
    @discardableResult
    private func writeIndex(session: String = "session_1", workDir: String) -> URL {
        let sessionDir = tmp
            .appendingPathComponent("sessions/wd_test/\(session)", isDirectory: true)
        let line = #"{"sessionId":"\#(session)","sessionDir":"\#(sessionDir.path)","workDir":"\#(workDir)"}"#
        try? (line + "\n").write(
            to: tmp.appendingPathComponent("session_index.jsonl"),
            atomically: true, encoding: .utf8
        )
        return sessionDir.appendingPathComponent("agents/main/wire.jsonl")
    }

    /// Two sessions sharing one workDir: index maps both, real wire files
    /// get controlled mtimes. Returns (old, new) wire URLs.
    private func writeSharedWorkDirSessions(
        workDir: String
    ) throws -> (old: URL, new: URL) {
        func wireURL(_ session: String) -> URL {
            tmp.appendingPathComponent(
                "sessions/wd_test/\(session)/agents/main/wire.jsonl")
        }
        let oldURL = wireURL("session_old")
        let newURL = wireURL("session_new")
        var lines: [String] = []
        for (session, url) in [("session_old", oldURL), ("session_new", newURL)] {
            let sessionDir = url.deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            FileManager.default.createFile(atPath: url.path, contents: Data())
            lines.append(
                #"{"sessionId":"\#(session)","sessionDir":"\#(sessionDir.path)","workDir":"\#(workDir)"}"#
            )
        }
        try (lines.joined(separator: "\n") + "\n").write(
            to: tmp.appendingPathComponent("session_index.jsonl"),
            atomically: true, encoding: .utf8
        )
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -3600)],
            ofItemAtPath: oldURL.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: newURL.path
        )
        return (oldURL, newURL)
    }

    func testTurnPromptSetsBusyTrue_forMatchingKimiPane() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .kimi], cwds: [paneId: "/tmp/kimi-p"], livePIDs: [paneId])

        let scanner = makeScanner(registry)
        let url = writeIndex(workDir: "/tmp/kimi-p")
        let line = #"{"type":"turn.prompt","input":[{"type":"text","text":"hi"}],"origin":{"kind":"user"},"time":1}"#
        scanner._test_processLine(line, fileURL: url)

        XCTAssertTrue(registry.isBusy(paneId))
    }

    func testStepEndEndTurnSetsBusyFalse_forMatchingKimiPane() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .kimi], cwds: [paneId: "/tmp/kimi-q"], livePIDs: [paneId])

        let scanner = makeScanner(registry)
        let url = writeIndex(workDir: "/tmp/kimi-q")
        let prompt = #"{"type":"turn.prompt","input":[],"origin":{"kind":"user"},"time":1}"#
        scanner._test_processLine(prompt, fileURL: url)
        XCTAssertTrue(registry.isBusy(paneId))

        let stepEnd = #"{"type":"context.append_loop_event","event":{"type":"step.end","turnId":"0","step":1,"usage":{"inputOther":1,"output":2,"inputCacheRead":3,"inputCacheCreation":0},"finishReason":"end_turn"}}"#
        scanner._test_processLine(stepEnd, fileURL: url)

        XCTAssertFalse(registry.isBusy(paneId))
    }

    func testStepEndToolUse_keepsBusy() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .kimi], cwds: [paneId: "/tmp/kimi-t"], livePIDs: [paneId])

        let scanner = makeScanner(registry)
        let url = writeIndex(workDir: "/tmp/kimi-t")
        let prompt = #"{"type":"turn.prompt","input":[],"origin":{"kind":"user"},"time":1}"#
        scanner._test_processLine(prompt, fileURL: url)

        let toolUse = #"{"type":"context.append_loop_event","event":{"type":"step.end","turnId":"0","step":1,"finishReason":"tool_use"}}"#
        scanner._test_processLine(toolUse, fileURL: url)

        XCTAssertTrue(registry.isBusy(paneId))
    }

    func testLLMRequestSetsModelAndEffort() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .kimi], cwds: [paneId: "/tmp/kimi-m"], livePIDs: [paneId])

        let scanner = makeScanner(registry)
        let url = writeIndex(workDir: "/tmp/kimi-m")
        let line = #"{"type":"llm.request","provider":"kimi","model":"k3","modelAlias":"kimi-code/k3","thinkingEffort":"max"}"#
        scanner._test_processLine(line, fileURL: url)

        XCTAssertEqual(registry.aiModelByPaneId[paneId], "k3")
        XCTAssertEqual(registry.aiEffortByPaneId[paneId], "max")
    }

    func testUsageRecordIngestsIntoContextStore() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .kimi], cwds: [paneId: "/tmp/kimi-u"], livePIDs: [paneId])

        let store = ContextInventoryStore()
        let scanner = makeScanner(registry, storeProvider: { _ in store })
        let url = writeIndex(workDir: "/tmp/kimi-u")
        let line = #"{"type":"usage.record","model":"kimi-code/k3","usage":{"inputOther":8271,"output":305,"inputCacheRead":19200,"inputCacheCreation":0},"usageScope":"turn"}"#
        scanner._test_processLine(line, fileURL: url)

        // Context fill = fresh input + cached input + output (the claude
        // usage-reconcile formula), window from the config's
        // max_context_size — no tier snapping.
        XCTAssertEqual(store.totalTokens, 8271 + 19200 + 305)
        XCTAssertEqual(store.cachedTokens, 19200)
        XCTAssertEqual(store.contextWindowMax, 1_048_576)
    }

    func testLLMRequest_zeroIngestsIntoColdStore() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .kimi], cwds: [paneId: "/tmp/kimi-z"], livePIDs: [paneId])

        let store = ContextInventoryStore()
        let scanner = makeScanner(registry, storeProvider: { _ in store })
        let url = writeIndex(workDir: "/tmp/kimi-z")
        let line = #"{"type":"llm.request","provider":"kimi","model":"k3","modelAlias":"kimi-code/k3","thinkingEffort":"max"}"#
        scanner._test_processLine(line, fileURL: url)

        // Session started but no turn has completed: the store leaves
        // the shimmer immediately with an explicit zero, window from
        // the config's max_context_size.
        XCTAssertFalse(store.isLoading)
        XCTAssertEqual(store.totalTokens, 0)
        XCTAssertEqual(store.cachedTokens, 0)
        XCTAssertEqual(store.contextWindowMax, 1_048_576)
    }

    func testLLMRequest_prefersWireMaxTokensOverConfig() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .kimi], cwds: [paneId: "/tmp/kimi-wt"], livePIDs: [paneId])

        let store = ContextInventoryStore()
        let scanner = makeScanner(registry, storeProvider: { _ in store })
        let url = writeIndex(workDir: "/tmp/kimi-wt")
        let line = #"{"type":"llm.request","provider":"kimi","model":"k3","modelAlias":"kimi-code/k3","thinkingEffort":"max","maxTokens":1006260}"#
        scanner._test_processLine(line, fileURL: url)

        XCTAssertEqual(store.contextWindowMax, 1_006_260)
    }

    func testLLMRequest_afterRealUsage_doesNotResetTotals() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .kimi], cwds: [paneId: "/tmp/kimi-nr"], livePIDs: [paneId])

        let store = ContextInventoryStore()
        let scanner = makeScanner(registry, storeProvider: { _ in store })
        let url = writeIndex(workDir: "/tmp/kimi-nr")
        let usage = #"{"type":"usage.record","model":"kimi-code/k3","usage":{"inputOther":8271,"output":305,"inputCacheRead":19200,"inputCacheCreation":0},"usageScope":"turn"}"#
        scanner._test_processLine(usage, fileURL: url)

        // Next turn's llm.request arrives while the store holds real
        // totals — it must not saw-tooth the bar back to zero.
        let line = #"{"type":"llm.request","provider":"kimi","model":"k3","modelAlias":"kimi-code/k3","thinkingEffort":"max","maxTokens":1006260}"#
        scanner._test_processLine(line, fileURL: url)

        XCTAssertEqual(store.totalTokens, 8271 + 19200 + 305)
        XCTAssertEqual(store.cachedTokens, 19200)
        XCTAssertEqual(store.contextWindowMax, 1_048_576)
    }

    func testWorkDirFallsBackToStateJSON() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .kimi], cwds: [paneId: "/tmp/kimi-sj"], livePIDs: [paneId])

        // Session dir with a state.json but no session_index entry.
        let sessionDir = tmp
            .appendingPathComponent("sessions/wd_test/session_2", isDirectory: true)
        try? FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        try? #"{"workDir":"/tmp/kimi-sj"}"#.write(
            to: sessionDir.appendingPathComponent("state.json"),
            atomically: true, encoding: .utf8
        )

        let scanner = makeScanner(registry)
        let url = sessionDir.appendingPathComponent("agents/main/wire.jsonl")
        let line = #"{"type":"turn.prompt","input":[],"origin":{"kind":"user"},"time":1}"#
        scanner._test_processLine(line, fileURL: url)

        XCTAssertTrue(registry.isBusy(paneId))
    }

    func testUsageRecord_fromSupersededSession_isDropped() throws {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .kimi], cwds: [paneId: "/tmp/kimi-re"], livePIDs: [paneId])

        let store = ContextInventoryStore()
        let scanner = makeScanner(registry, storeProvider: { _ in store })
        let (oldURL, newURL) = try writeSharedWorkDirSessions(workDir: "/tmp/kimi-re")
        let usage: (Int) -> String = { input in
            #"{"type":"usage.record","model":"kimi-code/k3","usage":{"inputOther":\#(input),"output":0,"inputCacheRead":0,"inputCacheCreation":0},"usageScope":"turn"}"#
        }

        // The old session's events arrive first (e.g. bootstrap replay) —
        // accepted as the first file seen for this workDir.
        scanner._test_processLine(usage(999), fileURL: oldURL)
        XCTAssertEqual(store.totalTokens, 999)

        // The newer session's file replaces it…
        scanner._test_processLine(usage(100), fileURL: newURL)
        XCTAssertEqual(store.totalTokens, 100)

        // …and a late write from the superseded session can't clobber it.
        scanner._test_processLine(usage(555), fileURL: oldURL)
        XCTAssertEqual(store.totalTokens, 100)
    }

    func testNoMatchingPane_busyUnchanged() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .kimi], cwds: [paneId: "/tmp/kimi-elsewhere"], livePIDs: [paneId])

        let scanner = makeScanner(registry)
        let url = writeIndex(workDir: "/tmp/kimi-different")
        let line = #"{"type":"turn.prompt","input":[],"origin":{"kind":"user"},"time":1}"#
        scanner._test_processLine(line, fileURL: url)

        XCTAssertFalse(registry.isBusy(paneId))
    }

    func testTurnSteerUserOrigin_setsBusyTrue() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .kimi], cwds: [paneId: "/tmp/kimi-st"], livePIDs: [paneId])

        let scanner = makeScanner(registry)
        let url = writeIndex(workDir: "/tmp/kimi-st")
        let line = #"{"type":"turn.steer","input":[{"type":"text","text":"also X"}],"origin":{"kind":"user"},"time":1}"#
        scanner._test_processLine(line, fileURL: url)

        XCTAssertTrue(registry.isBusy(paneId))
    }

    func testTurnSteerBackgroundTaskOrigin_doesNotTouchBusy() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .kimi], cwds: [paneId: "/tmp/kimi-sb"], livePIDs: [paneId])

        let scanner = makeScanner(registry)
        let url = writeIndex(workDir: "/tmp/kimi-sb")
        let line = #"{"type":"turn.steer","input":[{"type":"text","text":"<notification/>"}],"origin":{"kind":"background_task"},"time":1}"#
        scanner._test_processLine(line, fileURL: url)

        XCTAssertFalse(registry.isBusy(paneId))
    }

    func testAgentToolCallThenResult_tracksSubagentRun() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .kimi], cwds: [paneId: "/tmp/kimi-sub"], livePIDs: [paneId])

        let scanner = makeScanner(registry)
        let url = writeIndex(workDir: "/tmp/kimi-sub")
        let call = #"{"type":"context.append_loop_event","event":{"type":"tool.call","toolCallId":"tool_A1","turnId":"0","step":1,"name":"Agent","args":{"description":"调研布局","prompt":"…","subagent_type":"explore"}},"time":1000}"#
        scanner._test_processLine(call, fileURL: url)

        let store = registry.subagentStore(for: paneId)
        XCTAssertEqual(store.totalCount, 1)
        XCTAssertEqual(store.runningCount, 1)
        XCTAssertEqual(store.runs.first?.type, "explore")
        XCTAssertEqual(store.runs.first?.description, "调研布局")

        let result = #"{"type":"context.append_loop_event","event":{"type":"tool.result","toolCallId":"tool_A1","result":{"output":"done"}},"time":2000}"#
        scanner._test_processLine(result, fileURL: url)

        XCTAssertEqual(store.runningCount, 0)
        XCTAssertEqual(store.runs.first?.status, .done)
        // Session state for the next test isn't polluted.
        registry.releasePaneData(for: paneId)
    }

    func testAgentToolCall_usesWireModelAsParentLabel() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .kimi], cwds: [paneId: "/tmp/kimi-pm"], livePIDs: [paneId])

        let scanner = makeScanner(registry)
        let url = writeIndex(workDir: "/tmp/kimi-pm")
        scanner._test_processLine(
            #"{"type":"llm.request","provider":"kimi","model":"k3","modelAlias":"kimi-code/k3","thinkingEffort":"high"}"#,
            fileURL: url
        )
        scanner._test_processLine(
            #"{"type":"context.append_loop_event","event":{"type":"tool.call","toolCallId":"tool_B2","name":"Agent","args":{"description":"d","prompt":"p"}},"time":1000}"#,
            fileURL: url
        )

        XCTAssertEqual(registry.subagentStore(for: paneId).runs.first?.modelLabel, "k3")
        registry.releasePaneData(for: paneId)
    }
}
