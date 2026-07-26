// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class TranscriptTailReaderTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-transcript-tail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
    }

    private func url(_ name: String = "session-one.jsonl") -> URL {
        directory.appendingPathComponent(name)
    }

    private func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    private func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    private func replaceInPlace(_ text: String, at url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(text.utf8))
    }

    func testBackgroundReaderMatchesCurrentClaudeEventSequenceAndMetadata() async throws {
        let file = url()
        let line = #"{"type":"assistant","cwd":"/tmp/p","timestamp":"2026-07-11T01:02:03Z","message":{"model":"claude-opus-4-7","content":[{"type":"text","text":"hello"},{"type":"tool_use","id":"tool_1","name":"Read","input":{"path":"/tmp/a"}}],"usage":{"input_tokens":10,"output_tokens":2,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}"#
        try write(line + "\n", to: file)

        let delta = try await TranscriptTailReader().readClaude(
            url: file, offset: 0, remainder: Data()
        )

        XCTAssertEqual(delta.records.count, 1)
        let record = try XCTUnwrap(delta.records.first)
        XCTAssertEqual(record.cwd, "/tmp/p")
        XCTAssertEqual(record.model, "claude-opus-4-7")
        XCTAssertEqual(record.sessionStem, "session-one")
        XCTAssertEqual(record.turnKey, "/tmp/p::session-one")
        XCTAssertFalse(record.isSidechain)
        XCTAssertNil(record.marksBusy)
        XCTAssertEqual(record.timestamp, ISO8601DateFormatter().date(from: "2026-07-11T01:02:03Z"))
        XCTAssertEqual(record.events.count, 3)
        guard case .usage = record.events[0] else { return XCTFail("expected usage first") }
        guard case .assistantText(let text) = record.events[1] else {
            return XCTFail("expected assistant text second")
        }
        XCTAssertEqual(text.turnIndex, 0)
        XCTAssertEqual(text.tokenCount, AnthropicTokenizerFFI.shared.count("hello"))
        guard case .toolUse(let tool) = record.events[2] else {
            return XCTFail("expected tool use third")
        }
        XCTAssertEqual(tool.name, "Read")
        XCTAssertEqual(tool.arguments["path"], "/tmp/a")
        XCTAssertGreaterThan(tool.inputTokens, 0)
    }

    func testBackgroundDeltaCarriesTextTokenCountsForMainActorIngestion() async throws {
        let file = url()
        let lines = [
            #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"user text"}]}}"#,
            #"{"type":"assistant","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"assistant text"},{"type":"tool_use","id":"tool_1","name":"Read","input":{"path":"/tmp/a"}}]}}"#,
            #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"tool_result","tool_use_id":"tool_1","content":"tool result text"}]}}"#
        ]
        try write(lines.joined(separator: "\n") + "\n", to: file)

        let delta = try await TranscriptTailReader().readClaude(
            url: file, offset: 0, remainder: Data()
        )

        guard case .userMessage(let user) = delta.records[0].events[0],
              case .assistantText(let assistant) = delta.records[1].events[0],
              case .toolResult(let result) = delta.records[2].events[0]
        else { return XCTFail("expected user, assistant, and tool-result events") }
        XCTAssertEqual(user.tokenCount, AnthropicTokenizerFFI.shared.count("user text"))
        XCTAssertEqual(assistant.tokenCount, AnthropicTokenizerFFI.shared.count("assistant text"))
        XCTAssertEqual(result.tokenCount, AnthropicTokenizerFFI.shared.count("tool result text"))
    }

    func testUserTurnsAndSubagentDispatchResultPreserveLegacyOrder() async throws {
        let file = url()
        let lines = [
            #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"first"}]}}"#,
            #"{"type":"assistant","cwd":"/tmp/p","timestamp":"2026-07-11T01:02:03Z","message":{"content":[{"type":"tool_use","id":"task_1","name":"Task","input":{"subagent_type":"review","description":"Review it\nignored","prompt":"audit","model":"opus"}}]}}"#,
            #"{"type":"user","cwd":"/tmp/p","timestamp":"2026-07-11T01:02:05Z","message":{"content":[{"type":"tool_result","tool_use_id":"task_1","is_error":false,"content":[{"type":"text","text":"done"}]}]}}"#,
            #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"second"}]}}"#
        ]
        try write(lines.joined(separator: "\n") + "\n", to: file)

        let delta = try await TranscriptTailReader().readClaude(
            url: file, offset: 0, remainder: Data()
        )

        XCTAssertEqual(delta.records.map(\.events.count), [1, 2, 2, 1])
        guard case .userMessage(let first) = delta.records[0].events[0] else {
            return XCTFail("expected first user turn")
        }
        XCTAssertEqual(first.turnIndex, 1)
        guard case .toolUse = delta.records[1].events[0],
              case .subagentDispatch(let dispatch) = delta.records[1].events[1]
        else { return XCTFail("expected tool use then dispatch") }
        XCTAssertEqual(dispatch.description, "Review it")
        XCTAssertEqual(dispatch.modelOverride, "opus")
        guard case .toolResult(let toolResult) = delta.records[2].events[0],
              case .subagentResult(let result) = delta.records[2].events[1]
        else { return XCTFail("expected tool result then subagent result") }
        XCTAssertEqual(toolResult.content, "done")
        XCTAssertFalse(result.isError)
        guard case .userMessage(let second) = delta.records[3].events[0] else {
            return XCTFail("expected second user turn")
        }
        XCTAssertEqual(second.turnIndex, 2, "tool-result wrappers must not advance the turn")
    }

    func testSidechainIsMarkedForMainActorExclusion() async throws {
        let file = url("subagent.jsonl")
        try write(#"{"type":"assistant","cwd":"/tmp/p","isSidechain":true,"message":{"model":"claude-haiku-4-5","content":[],"usage":{"input_tokens":1}}}"# + "\n", to: file)

        let delta = try await TranscriptTailReader().readClaude(
            url: file, offset: 0, remainder: Data()
        )

        XCTAssertEqual(delta.records.count, 1)
        XCTAssertTrue(delta.records[0].isSidechain)
        XCTAssertEqual(delta.records[0].model, "claude-haiku-4-5")
        XCTAssertTrue(delta.records[0].events.isEmpty)
    }

    func testSplitLineFirstReadEmitsZeroSecondReadExactlyOne() async throws {
        let file = url()
        let first = #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"hel"#
        let second = #"lo"}]}}"# + "\n"
        try write(first, to: file)
        let reader = TranscriptTailReader()

        let delta1 = try await reader.readClaude(url: file, offset: 0, remainder: Data())
        XCTAssertTrue(delta1.records.isEmpty)
        XCTAssertEqual(delta1.nextOffset, UInt64(Data(first.utf8).count))
        XCTAssertEqual(delta1.remainder, Data(first.utf8))

        try append(second, to: file)
        let delta2 = try await reader.readClaude(
            url: file, offset: delta1.nextOffset, remainder: delta1.remainder
        )
        XCTAssertEqual(delta2.records.count, 1)
        XCTAssertTrue(delta2.remainder.isEmpty)
        XCTAssertEqual(delta2.nextOffset, UInt64(Data((first + second).utf8).count))
        guard case .userMessage(let message) = delta2.records[0].events.first else {
            return XCTFail("expected completed user record")
        }
        XCTAssertEqual(message.text, "hello")
        XCTAssertFalse(delta2.didReset, "an ordinary append must preserve continuity")
    }

    func testCRLFInvalidAndMultipleLinesConsumePhysicalBytes() async throws {
        let file = url()
        let text = "not-json\r\n"
            + #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"one"}]}}"# + "\r\n"
            + #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"two"}]}}"# + "\n"
        try write(text, to: file)

        let delta = try await TranscriptTailReader().readClaude(
            url: file, offset: 0, remainder: Data()
        )

        XCTAssertEqual(delta.records.count, 2)
        XCTAssertEqual(delta.nextOffset, UInt64(Data(text.utf8).count))
        XCTAssertTrue(delta.remainder.isEmpty)
    }

    func testTruncateResetsOffsetRemainderAndTurnBoundary() async throws {
        let file = url()
        let first = #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"the original record is deliberately much longer"}]}}"# + "\n"
        try write(first, to: file)
        let reader = TranscriptTailReader()
        let delta1 = try await reader.readClaude(url: file, offset: 0, remainder: Data())

        let replacement = #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"new"}]}}"# + "\n"
        XCTAssertLessThan(Data(replacement.utf8).count, Data(first.utf8).count)
        try write(replacement, to: file)
        let delta2 = try await reader.readClaude(
            url: file,
            offset: delta1.nextOffset,
            remainder: Data("stale".utf8)
        )

        XCTAssertTrue(delta2.didReset)
        XCTAssertEqual(delta2.records.count, 1)
        guard let record = delta2.records.first,
              case .userMessage(let message) = record.events.first
        else {
            return XCTFail("expected replacement user record")
        }
        XCTAssertEqual(message.turnIndex, 1)
    }

    func testAtomicReplacementAtSamePathResetsSessionEvenWhenLarger() async throws {
        let file = url()
        let original = #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"first"}]}}"# + "\n"
        try write(original, to: file)
        let reader = TranscriptTailReader()
        let delta1 = try await reader.readClaude(url: file, offset: 0, remainder: Data())

        let replacementURL = url("replacement.jsonl")
        let replacement = #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"replacement is deliberately longer"}]}}"# + "\n"
        try write(replacement, to: replacementURL)
        _ = try FileManager.default.replaceItemAt(file, withItemAt: replacementURL)
        let delta2 = try await reader.readClaude(
            url: file, offset: delta1.nextOffset, remainder: delta1.remainder
        )

        XCTAssertTrue(delta2.didReset)
        XCTAssertEqual(delta2.records.count, 1)
        guard case .userMessage(let message) = delta2.records[0].events[0] else {
            return XCTFail("expected replacement user record")
        }
        XCTAssertEqual(message.turnIndex, 1)
    }

    func testSameInodeTruncateAndRegrowResetsCompleteLineAndTurnState() async throws {
        let file = url()
        let original = #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"first"}]}}"# + "\n"
        try write(original, to: file)
        let reader = TranscriptTailReader()
        let delta1 = try await reader.readClaude(url: file, offset: 0, remainder: Data())

        let replacement = #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"replacement transcript is deliberately longer than the complete original record"}]}}"# + "\n"
        XCTAssertGreaterThanOrEqual(Data(replacement.utf8).count, Int(delta1.nextOffset))
        try replaceInPlace(replacement, at: file)

        let delta2 = try await reader.readClaude(
            url: file, offset: delta1.nextOffset, remainder: delta1.remainder
        )

        XCTAssertTrue(delta2.didReset)
        XCTAssertEqual(delta2.records.count, 1)
        guard case .userMessage(let message) = delta2.records[0].events[0] else {
            return XCTFail("expected replacement user record")
        }
        XCTAssertEqual(message.turnIndex, 1, "replacement must reset Claude turn state")
        XCTAssertTrue(message.text.hasPrefix("replacement transcript"))
    }

    func testSameInodeTruncateAndRegrowDropsPartialRemainder() async throws {
        let file = url()
        let partial = #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"stale partial"#
        try write(partial, to: file)
        let reader = TranscriptTailReader()
        let delta1 = try await reader.readClaude(url: file, offset: 0, remainder: Data())
        XCTAssertEqual(delta1.remainder, Data(partial.utf8))

        let replacement = #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"fresh replacement that is longer than the stale partial remainder"}]}}"# + "\n"
        XCTAssertGreaterThanOrEqual(Data(replacement.utf8).count, Int(delta1.nextOffset))
        try replaceInPlace(replacement, at: file)

        let delta2 = try await reader.readClaude(
            url: file, offset: delta1.nextOffset, remainder: delta1.remainder
        )

        XCTAssertTrue(delta2.didReset)
        XCTAssertTrue(delta2.remainder.isEmpty)
        XCTAssertEqual(delta2.records.count, 1)
        guard let record = delta2.records.first,
              case .userMessage(let message) = record.events.first
        else {
            return XCTFail("expected fresh replacement record")
        }
        XCTAssertEqual(message.text, "fresh replacement that is longer than the stale partial remainder")
        XCTAssertEqual(message.turnIndex, 1)
    }

    func testInitialReadRewriteBeforeCommitReturnsOnlyCompleteReplacement() async throws {
        let file = url()
        let original = #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"original bootstrap"}]}}"# + "\n"
        let replacement = #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"complete replacement bootstrap that is deliberately longer"}]}}"# + "\n"
        try write(original, to: file)
        let reader = TranscriptTailReader(afterReadBeforeCommit: { url, requestedOffset, attempt in
            guard requestedOffset == 0, attempt == 0 else { return }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 0)
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: Data(replacement.utf8))
        })

        let delta = try await reader.readClaude(url: file, offset: 0, remainder: Data())

        XCTAssertTrue(delta.didReset)
        XCTAssertEqual(delta.nextOffset, UInt64(Data(replacement.utf8).count))
        XCTAssertEqual(delta.records.count, 1)
        guard let record = delta.records.first,
              case .userMessage(let message) = record.events.first
        else { return XCTFail("expected replacement bootstrap only") }
        XCTAssertEqual(message.text, "complete replacement bootstrap that is deliberately longer")
        XCTAssertEqual(message.turnIndex, 1)
    }

    func testContinuationRewriteBeforeCommitDiscardsFreshAndRestartsAtZero() async throws {
        let file = url()
        let original = #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"first turn"}]}}"# + "\n"
        let appended = #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"must never publish"}]}}"# + "\n"
        let replacement = #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"full replacement after continuation race"}]}}"# + "\n"
        try write(original, to: file)
        let reader = TranscriptTailReader(afterReadBeforeCommit: { url, requestedOffset, attempt in
            guard requestedOffset > 0, attempt == 0 else { return }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 0)
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: Data(replacement.utf8))
        })
        let delta1 = try await reader.readClaude(url: file, offset: 0, remainder: Data())
        try append(appended, to: file)

        let delta2 = try await reader.readClaude(
            url: file, offset: delta1.nextOffset, remainder: delta1.remainder
        )

        XCTAssertTrue(delta2.didReset)
        XCTAssertEqual(delta2.nextOffset, UInt64(Data(replacement.utf8).count))
        XCTAssertEqual(delta2.records.count, 1)
        guard let record = delta2.records.first,
              case .userMessage(let message) = record.events.first
        else { return XCTFail("expected replacement record only") }
        XCTAssertEqual(message.text, "full replacement after continuation race")
        XCTAssertEqual(message.turnIndex, 1, "discarded continuation must reset turn state")
    }

    func testRepeatedRewriteBeforeCommitFailsClosedAfterBoundedRetry() async throws {
        let file = url()
        let versions = [
            #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"replacement one"}]}}"# + "\n",
            #"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"replacement two"}]}}"# + "\n"
        ]
        try write(#"{"type":"user","cwd":"/tmp/p","message":{"content":[{"type":"text","text":"original"}]}}"# + "\n", to: file)
        let reader = TranscriptTailReader(afterReadBeforeCommit: { url, _, attempt in
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 0)
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: Data(versions[attempt].utf8))
        })

        do {
            _ = try await reader.readClaude(url: file, offset: 0, remainder: Data())
            XCTFail("continuously changing input must not publish a delta")
        } catch {
            // Expected: the reader retries once from zero, then fails closed.
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), versions[1])
    }

    func testCodexReaderParsesCompleteLinesAndSignalsSessionReset() async throws {
        let file = url("rollout-test.jsonl")
        let first = #"{"type":"session_meta","payload":{"cwd":"/tmp/p"}}"# + "\n"
            + #"{"type":"turn_context","payload":{"cwd":"/tmp/p","model":"gpt-5.5","collaboration_mode":{"settings":{"reasoning_effort":"xhigh"}}}}"# + "\n"
        try write(first, to: file)
        let reader = TranscriptTailReader()

        let delta1 = try await reader.readCodex(url: file, offset: 0, remainder: Data())
        XCTAssertEqual(delta1.events.count, 2)
        guard case .sessionMeta(let cwd) = delta1.events[0],
              case .turnContext(_, let model, let effort) = delta1.events[1]
        else { return XCTFail("expected codex session sequence") }
        XCTAssertEqual(cwd, "/tmp/p")
        XCTAssertEqual(model, "gpt-5.5")
        XCTAssertEqual(effort, "xhigh")

        try write(#"{"type":"session_meta","payload":{"cwd":"/tmp/new"}}"# + "\n", to: file)
        let delta2 = try await reader.readCodex(
            url: file, offset: delta1.nextOffset + 1, remainder: Data("stale".utf8)
        )
        XCTAssertTrue(delta2.didReset)
        XCTAssertEqual(delta2.events, [.sessionMeta(cwd: "/tmp/new")])
    }

    func testCodexBootstrapPreservesHeadEightAndTailTwelveSelection() async throws {
        let file = url("rollout-bootstrap.jsonl")
        var lines = [#"{"type":"session_meta","payload":{"cwd":"/tmp/head"}}"#]
        lines += (1...23).map { index in
            #"{"type":"turn_context","payload":{"cwd":"/tmp/\#(index)","model":"gpt-\#(index)"}}"#
        }
        try write(lines.joined(separator: "\n") + "\n", to: file)

        let delta = try await TranscriptTailReader().readCodexBootstrap(url: file)

        XCTAssertEqual(delta.events.count, 20)
        guard case .sessionMeta(let head) = delta.events[0],
              case .turnContext(let lastHead, _, _) = delta.events[7],
              case .turnContext(let firstTail, _, _) = delta.events[8],
              case .turnContext(let lastTail, _, _) = delta.events[19]
        else { return XCTFail("expected legacy head/tail bootstrap sequence") }
        XCTAssertEqual(head, "/tmp/head")
        XCTAssertEqual(lastHead, "/tmp/7")
        XCTAssertEqual(firstTail, "/tmp/12")
        XCTAssertEqual(lastTail, "/tmp/23")
    }

    func testCodexBootstrapPreservesActiveLifecycleOutsideTailWindow() async throws {
        let file = url("rollout-bootstrap-active.jsonl")
        var lines = [#"{"type":"session_meta","payload":{"cwd":"/tmp/active"}}"#]
        lines += (1...7).map { _ in #"{"type":"response_item","payload":{}}"# }
        lines.append(#"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn-1"}}"#)
        lines += (1...20).map { index in
            #"{"type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":256000,"last_token_usage":{"input_tokens":\#(index),"cached_input_tokens":0}}}}"#
        }
        try write(lines.joined(separator: "\n") + "\n", to: file)

        let delta = try await TranscriptTailReader().readCodexBootstrap(url: file)

        XCTAssertEqual(delta.events.last, .taskStarted)
    }
}
