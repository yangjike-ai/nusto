import Foundation
import XCTest
@testable import Nusto

final class GrokLifecycleTests: XCTestCase {
    private let generation = UUID()

    func testHookParserKeepsOnlySanitizedFields() throws {
        let data = Data(
            """
            {
              "event":"UserPromptSubmit",
              "source":"grok",
              "tty":"/dev/ttys001",
              "session_id":"session-a",
              "prompt_id":"prompt-a",
              "stop_reason":"",
              "notification_type":"",
              "event_id":"event-a",
              "occurred_at":"2026-07-26T00:00:00.123Z",
              "ts":123,
              "payload":{"secret":"must be ignored"}
            }
            """.utf8
        )
        let event = try XCTUnwrap(
            GrokHookEventParser.parse(data, homeGeneration: generation)
        )
        XCTAssertEqual(event.name, .userPromptSubmit)
        XCTAssertEqual(event.sessionID.rawValue, "session-a")
        XCTAssertEqual(event.promptID?.rawValue, "prompt-a")
        XCTAssertEqual(event.tty, "/dev/ttys001")
        XCTAssertEqual(event.homeGeneration, generation)
        XCTAssertEqual(
            try XCTUnwrap(event.replayBoundary).timeIntervalSince1970,
            try XCTUnwrap(
                fractionalRFC3339Date("2026-07-26T00:00:00.123Z")
            ).timeIntervalSince1970,
            accuracy: 0.000_001
        )
    }

    func testHookParserRejectsWrongSourceUnknownEventAndMissingSession() {
        for json in [
            #"{"event":"Stop","source":"claude","session_id":"s","ts":1}"#,
            #"{"event":"ToolUse","source":"grok","session_id":"s","ts":1}"#,
            #"{"event":"Stop","source":"grok","session_id":"","ts":1}"#,
        ] {
            XCTAssertNil(
                GrokHookEventParser.parse(Data(json.utf8), homeGeneration: generation)
            )
        }
    }

    func testUpdateParserAcceptsOnlyOfficialTurnCompletedEnvelope() throws {
        let data = Data(
            """
            {
              "timestamp":1785024000,
              "method":"_x.ai/session/update",
              "params":{
                "sessionId":"session-a",
                "update":{
                  "sessionUpdate":"turn_completed",
                  "prompt_id":"prompt-a",
                  "stop_reason":"end_turn",
                  "agent_result":"PRIVATE",
                  "usage":{"tokens":123}
                },
                "_meta":{
                  "eventId":"event-a",
                  "agentTimestampMs":1785024000123
                }
              }
            }
            """.utf8
        )
        let update = try XCTUnwrap(
            GrokSessionUpdateParser.parse(data, homeGeneration: generation)
        )
        XCTAssertEqual(update.sessionID.rawValue, "session-a")
        XCTAssertEqual(update.promptID.rawValue, "prompt-a")
        XCTAssertEqual(update.stopReason, "end_turn")
        XCTAssertEqual(update.eventID?.rawValue, "event-a")
        XCTAssertEqual(update.homeGeneration, generation)
        XCTAssertEqual(
            try XCTUnwrap(update.occurredAt).timeIntervalSince1970,
            1_785_024_000.123,
            accuracy: 0.000_001
        )
        XCTAssertTrue(update.occurredAtIsPrecise)

        let otherMethod = data.replacingOccurrences(
            of: Data(#""_x.ai/session/update""#.utf8),
            with: Data(#""session/update""#.utf8)
        )
        XCTAssertNil(
            GrokSessionUpdateParser.parse(otherMethod, homeGeneration: generation)
        )
        let otherUpdate = data.replacingOccurrences(
            of: Data(#""turn_completed""#.utf8),
            with: Data(#""agent_message_chunk""#.utf8)
        )
        XCTAssertNil(
            GrokSessionUpdateParser.parse(otherUpdate, homeGeneration: generation)
        )
    }

    func testUpdatesLocatorEnumeratesOneCWDLevelAndRejectsAmbiguity() throws {
        let root = canonicalTemporaryDirectory()
            .appendingPathComponent("nusto-grok-locator-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let homeURL = root.appendingPathComponent(".grok", isDirectory: true)
        let sessions = homeURL.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let home = GrokHomeSelection(
            url: homeURL,
            source: .settingsOverride,
            generation: generation
        )
        let rawSessionID = UUID().uuidString.lowercased()
        let sessionID = try XCTUnwrap(GrokExternalSessionID(rawSessionID))
        let first = sessions
            .appendingPathComponent("encoded-cwd-a", isDirectory: true)
            .appendingPathComponent(rawSessionID, isDirectory: true)
            .appendingPathComponent("updates.jsonl")
        try FileManager.default.createDirectory(
            at: first.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data().write(to: first)
        XCTAssertEqual(
            try GrokSessionUpdatesLocator.locate(home: home, sessionID: sessionID),
            first
        )

        let second = sessions
            .appendingPathComponent("encoded-cwd-b", isDirectory: true)
            .appendingPathComponent(rawSessionID, isDirectory: true)
            .appendingPathComponent("updates.jsonl")
        try FileManager.default.createDirectory(
            at: second.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data().write(to: second)
        XCTAssertThrowsError(
            try GrokSessionUpdatesLocator.locate(home: home, sessionID: sessionID)
        ) { error in
            XCTAssertEqual(
                error as? GrokSessionUpdatesLocationError,
                .ambiguous(matchCount: 2)
            )
        }
    }

    func testUpdatesLocatorRejectsNonUUIDSessionAndSymlink() throws {
        let root = canonicalTemporaryDirectory()
            .appendingPathComponent("nusto-grok-locator-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let homeURL = root.appendingPathComponent(".grok", isDirectory: true)
        let sessions = homeURL.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let home = GrokHomeSelection(
            url: homeURL,
            source: .settingsOverride,
            generation: generation
        )
        let invalid = try XCTUnwrap(GrokExternalSessionID("../escape"))
        XCTAssertThrowsError(
            try GrokSessionUpdatesLocator.locate(home: home, sessionID: invalid)
        ) { error in
            XCTAssertEqual(error as? GrokSessionUpdatesLocationError, .invalidSessionID)
        }

        let rawSessionID = UUID().uuidString.lowercased()
        let sessionID = try XCTUnwrap(GrokExternalSessionID(rawSessionID))
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data().write(to: outside.appendingPathComponent("updates.jsonl"))
        let cwd = sessions.appendingPathComponent("encoded-cwd", isDirectory: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: cwd.appendingPathComponent(rawSessionID),
            withDestinationURL: outside
        )
        XCTAssertThrowsError(
            try GrokSessionUpdatesLocator.locate(home: home, sessionID: sessionID)
        ) { error in
            XCTAssertEqual(error as? GrokSessionUpdatesLocationError, .notFound)
        }

        try FileManager.default.removeItem(at: sessions)
        try FileManager.default.createSymbolicLink(
            at: sessions,
            withDestinationURL: outside
        )
        XCTAssertThrowsError(
            try GrokSessionUpdatesLocator.locate(home: home, sessionID: sessionID)
        ) { error in
            XCTAssertEqual(
                error as? GrokSessionUpdatesLocationError,
                .sessionsDirectoryMissing
            )
        }
    }

    func testIncrementalReaderHandlesPartialLinesTruncateAndRotation() throws {
        let root = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("nusto-grok-tail-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("updates.jsonl")
        try Data("one".utf8).write(to: url)

        var reader = GrokIncrementalLineReader(
            fileURL: url,
            skipExistingOnFirstPoll: false
        )
        XCTAssertEqual(try reader.readAvailableLines(), [])
        try append(Data("\ntwo\npartial".utf8), to: url)
        XCTAssertEqual(
            try reader.readAvailableLines().map { String(decoding: $0, as: UTF8.self) },
            ["one", "two"]
        )
        try append(Data("-done\n".utf8), to: url)
        XCTAssertEqual(
            try reader.readAvailableLines().map { String(decoding: $0, as: UTF8.self) },
            ["partial-done"]
        )

        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data("after-truncate\n".utf8))
        try handle.close()
        XCTAssertEqual(
            try reader.readAvailableLines().map { String(decoding: $0, as: UTF8.self) },
            ["after-truncate"]
        )

        let replacement = root.appendingPathComponent("replacement")
        try Data("after-rotate\n".utf8).write(to: replacement)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: replacement, to: url)
        XCTAssertEqual(
            try reader.readAvailableLines().map { String(decoding: $0, as: UTF8.self) },
            ["after-rotate"]
        )
    }

    func testHookListenerReadsEventWrittenBeforeItsFirstPoll() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-grok-hook-listener-\(UUID()).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(
            """
            {"event":"UserPromptSubmit","source":"grok","session_id":"session-a","ts":1}

            """.utf8
        ).write(to: url)
        let listener = GrokHookEventListener(
            eventURL: url,
            homeGeneration: generation,
            skipExisting: false
        )

        let events = try await listener.readAvailableEvents()

        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.name, .userPromptSubmit)
        XCTAssertEqual(events.first?.sessionID.rawValue, "session-a")
    }

    func testIncrementalReaderDropsOversizedLineWithoutPoisoningNextLine() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-grok-tail-\(UUID())")
        defer { try? FileManager.default.removeItem(at: url) }
        let oversized = Data(repeating: 0x78, count: 1_100)
            + Data("\nok\n".utf8)
        try oversized.write(to: url)
        var reader = GrokIncrementalLineReader(
            fileURL: url,
            skipExistingOnFirstPoll: false,
            maximumLineBytes: 1_024
        )
        XCTAssertEqual(
            try reader.readAvailableLines().map { String(decoding: $0, as: UTF8.self) },
            ["ok"]
        )
    }

    func testIncrementalReaderBoundsEachPollAndDrainsBacklogIncrementally() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-grok-tail-\(UUID())")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("one\ntwo\nthree\n".utf8).write(to: url)
        var reader = GrokIncrementalLineReader(
            fileURL: url,
            skipExistingOnFirstPoll: false,
            maximumReadBytesPerPoll: 4
        )

        XCTAssertEqual(
            try reader.readAvailableLines().map { String(decoding: $0, as: UTF8.self) },
            ["one"]
        )
        XCTAssertEqual(
            try reader.readAvailableLines().map { String(decoding: $0, as: UTF8.self) },
            ["two"]
        )
        XCTAssertEqual(try reader.readAvailableLines(), [])
        XCTAssertEqual(
            try reader.readAvailableLines().map { String(decoding: $0, as: UTF8.self) },
            ["three"]
        )
    }

    func testIncrementalReaderTailDropsPartialHistoricalPrefix() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-grok-tail-\(UUID())")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("discard\nkeep\n".utf8).write(to: url)
        var reader = GrokIncrementalLineReader(
            fileURL: url,
            skipExistingOnFirstPoll: false,
            initialTailBytes: 7
        )

        XCTAssertEqual(
            try reader.readAvailableLines().map { String(decoding: $0, as: UTF8.self) },
            ["keep"]
        )
    }

    func testIncrementalReaderTailPreservesRecordAtExactBoundary() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-grok-tail-\(UUID())")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("discard\nkeep\n".utf8).write(to: url)
        var reader = GrokIncrementalLineReader(
            fileURL: url,
            skipExistingOnFirstPoll: false,
            initialTailBytes: Data("keep\n".utf8).count
        )

        XCTAssertEqual(
            try reader.readAvailableLines().map { String(decoding: $0, as: UTF8.self) },
            ["keep"]
        )
    }

    func testTailerReplaySinceCapturesPrePollCompletionWithoutOldHistory() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-grok-replay-\(UUID()).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let old = updateEnvelope(
            timestamp: 1_785_024_000,
            promptID: "old",
            agentTimestampMilliseconds: 1_785_024_000_050
        )
        let missingTimestamp = updateEnvelope(timestamp: nil, promptID: "missing")
        let current = updateEnvelope(
            timestamp: 1_785_024_000,
            promptID: "current",
            agentTimestampMilliseconds: 1_785_024_000_200
        )
        try Data("\(old)\n\(missingTimestamp)\n\(current)\n".utf8).write(to: url)
        let boundary = try XCTUnwrap(
            fractionalRFC3339Date("2026-07-26T00:00:00.100Z")
        )
        let parsedCurrent = try XCTUnwrap(
            GrokSessionUpdateParser.parse(
                Data(current.utf8),
                homeGeneration: generation
            )
        )
        XCTAssertGreaterThan(try XCTUnwrap(parsedCurrent.occurredAt), boundary)
        XCTAssertTrue(parsedCurrent.occurredAtIsPrecise)
        var replayReader = GrokIncrementalLineReader(
            fileURL: url,
            skipExistingOnFirstPoll: false,
            initialTailBytes: 64 * 1_024
        )
        let replayLines = try replayReader.readAvailableLines()
        XCTAssertEqual(replayLines.count, 3)
        XCTAssertEqual(
            replayLines.compactMap {
                GrokSessionUpdateParser.parse(
                    $0,
                    homeGeneration: generation
                )
            }.filter {
                guard let occurredAt = $0.occurredAt else { return false }
                if $0.occurredAtIsPrecise {
                    return occurredAt >= boundary
                }
                return occurredAt.timeIntervalSince1970 >= floor(
                    boundary.timeIntervalSince1970
                )
            }.map(\.promptID.rawValue),
            ["current"]
        )
        let tailer = GrokSessionUpdatesTailer(
            updatesURL: url,
            homeGeneration: generation,
            replaySince: boundary,
            replayTailBytes: 64 * 1_024
        )

        let completions = try await tailer.readAvailableCompletions()
        XCTAssertEqual(completions.map(\.promptID.rawValue), ["current"])
    }

    func testTailerAcceptsTurnCompletionLargerThanOneMiBWithinBound() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-grok-large-completion-\(UUID()).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let privateResult = String(repeating: "x", count: 1_100_000)
        let line = #"{"timestamp":1785024000,"method":"_x.ai/session/update","params":{"sessionId":"session-a","update":{"sessionUpdate":"turn_completed","prompt_id":"large","stop_reason":"end_turn","agent_result":""#
            + privateResult
            + #""},"_meta":{"agentTimestampMs":1785024000200}}}"#
        try Data("\(line)\n".utf8).write(to: url)
        XCTAssertNotNil(
            GrokSessionUpdateParser.parse(
                Data(line.utf8),
                homeGeneration: generation
            )
        )
        var reader = GrokIncrementalLineReader(
            fileURL: url,
            skipExistingOnFirstPoll: false,
            maximumLineBytes: 8 * 1_024 * 1_024
        )
        var lines: [Data] = []
        for _ in 0..<3 where lines.isEmpty {
            lines = try reader.readAvailableLines()
        }
        XCTAssertEqual(lines.count, 1)
        XCTAssertNotNil(
            lines.first.flatMap {
                GrokSessionUpdateParser.parse($0, homeGeneration: generation)
            }
        )
        let tailer = GrokSessionUpdatesTailer(
            updatesURL: url,
            homeGeneration: generation,
            skipExisting: false
        )

        var completions: [GrokSessionUpdate] = []
        for _ in 0..<3 where completions.isEmpty {
            completions = try await tailer.readAvailableCompletions()
        }

        XCTAssertEqual(completions.map(\.promptID.rawValue), ["large"])
        XCTAssertEqual(completions.first?.stopReason, "end_turn")
    }

    func testReplaySinceCapturesCompletionLargerThanOneMiB() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-grok-large-replay-\(UUID()).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let privateResult = String(repeating: "x", count: 1_100_000)
        let line = #"{"timestamp":1785024000,"method":"_x.ai/session/update","params":{"sessionId":"session-a","update":{"sessionUpdate":"turn_completed","prompt_id":"large-replay","stop_reason":"end_turn","agent_result":""#
            + privateResult
            + #""},"_meta":{"agentTimestampMs":1785024000200}}}"#
        try Data("\(line)\n".utf8).write(to: url)
        let boundary = try XCTUnwrap(
            fractionalRFC3339Date("2026-07-26T00:00:00.100Z")
        )
        let tailer = GrokSessionUpdatesTailer(
            updatesURL: url,
            homeGeneration: generation,
            replaySince: boundary,
            replayTailBytes: 1_048_576
        )

        var completions: [GrokSessionUpdate] = []
        for _ in 0..<3 where completions.isEmpty {
            completions = try await tailer.readAvailableCompletions()
        }

        XCTAssertEqual(completions.map(\.promptID.rawValue), ["large-replay"])
    }

    func testLifecycleRequiresMatchingTurnCompletedBeforeIdle() throws {
        var store = GrokLifecycleStore()
        let session = try XCTUnwrap(GrokExternalSessionID("session-a"))
        let prompt = try XCTUnwrap(GrokPromptID("prompt-a"))

        var effect = store.apply(hook(.userPromptSubmit, session: session, prompt: prompt))
        XCTAssertEqual(changed(effect)?.phase, .busy)

        effect = store.apply(
            hook(.stop, session: session, prompt: prompt, stopReason: "end_turn")
        )
        XCTAssertEqual(changed(effect)?.phase, .finishing)

        let wrongPrompt = try XCTUnwrap(GrokPromptID("older"))
        XCTAssertEqual(
            store.apply(update(session: session, prompt: wrongPrompt)),
            .unchanged
        )
        XCTAssertEqual(store.snapshots[session]?.phase, .finishing)

        effect = store.apply(update(session: session, prompt: prompt))
        XCTAssertEqual(changed(effect)?.phase, .idle)
        XCTAssertNil(changed(effect)?.activePromptID)
        XCTAssertEqual(changed(effect)?.lastCompletedPromptID, prompt)
        guard case .turnCompleted(let completion) = effect else {
            return XCTFail("expected exact durable completion effect")
        }
        XCTAssertEqual(completion.promptID, prompt)
        XCTAssertEqual(completion.turnGeneration, 1)
    }

    func testNewerTurnCannotBeIdledByOlderCompletion() throws {
        var store = GrokLifecycleStore()
        let session = try XCTUnwrap(GrokExternalSessionID("session-a"))
        let oldPrompt = try XCTUnwrap(GrokPromptID("prompt-old"))
        let newPrompt = try XCTUnwrap(GrokPromptID("prompt-new"))
        _ = store.apply(hook(.userPromptSubmit, session: session, prompt: oldPrompt))
        _ = store.apply(hook(.stop, session: session, prompt: oldPrompt, stopReason: "end_turn"))
        _ = store.apply(hook(.userPromptSubmit, session: session, prompt: newPrompt))

        XCTAssertEqual(store.apply(update(session: session, prompt: oldPrompt)), .unchanged)
        XCTAssertEqual(store.snapshots[session]?.phase, .busy)
        XCTAssertEqual(store.snapshots[session]?.activePromptID, newPrompt)
    }

    func testMissingHookPromptIDBindsDurableCompletionToCurrentTurn() throws {
        var store = GrokLifecycleStore()
        let session = try XCTUnwrap(GrokExternalSessionID("session-a"))
        let durablePrompt = try XCTUnwrap(GrokPromptID("persisted-prompt"))

        let started = store.apply(
            hook(.userPromptSubmit, session: session, prompt: nil)
        )
        XCTAssertEqual(changed(started)?.phase, .busy)
        XCTAssertNil(changed(started)?.activePromptID)
        XCTAssertEqual(
            changed(
                store.apply(
                    hook(
                        .stop,
                        session: session,
                        prompt: nil,
                        stopReason: "end_turn"
                    )
                )
            )?.phase,
            .finishing
        )

        let effect = store.apply(update(session: session, prompt: durablePrompt))
        guard case .turnCompleted(let completion) = effect else {
            return XCTFail("expected durable prompt to bind the pending generation")
        }
        XCTAssertEqual(completion.promptID, durablePrompt)
        XCTAssertEqual(completion.turnGeneration, 1)
        XCTAssertEqual(completion.snapshot.phase, .idle)
    }

    func testInterruptedMissingPromptDoesNotConsumeNextTurnsCompletion() throws {
        var store = GrokLifecycleStore()
        let session = try XCTUnwrap(GrokExternalSessionID("session-a"))
        let promptB = try XCTUnwrap(GrokPromptID("persisted-b"))
        let startedA = Date(timeIntervalSince1970: 100)
        let startedB = Date(timeIntervalSince1970: 200)
        _ = store.apply(
            hook(.userPromptSubmit, session: session, replayBoundary: startedA)
        )
        // No Stop/StopFailure: A was interrupted. B must replace A's
        // unidentifiable pending entry instead of inheriting it.
        _ = store.apply(
            hook(.userPromptSubmit, session: session, replayBoundary: startedB)
        )

        let current = store.apply(
            update(
                session: session,
                prompt: promptB,
                occurredAt: startedB.addingTimeInterval(1)
            )
        )
        guard case .turnCompleted(let completion) = current else {
            return XCTFail("expected B to complete the current generation")
        }
        XCTAssertEqual(completion.promptID, promptB)
        XCTAssertEqual(completion.turnGeneration, 2)
        XCTAssertEqual(completion.snapshot.phase, .idle)
    }

    func testMissingPromptRejectsCompletionBeforeReplayBoundary() throws {
        var store = GrokLifecycleStore()
        let session = try XCTUnwrap(GrokExternalSessionID("session-a"))
        let stalePrompt = try XCTUnwrap(GrokPromptID("stale"))
        let currentPrompt = try XCTUnwrap(GrokPromptID("current"))
        let boundary = Date(timeIntervalSince1970: 200)
        _ = store.apply(
            hook(.userPromptSubmit, session: session, replayBoundary: boundary)
        )

        XCTAssertEqual(
            store.apply(
                update(
                    session: session,
                    prompt: stalePrompt,
                    occurredAt: boundary.addingTimeInterval(-1)
                )
            ),
            .unchanged
        )
        XCTAssertEqual(store.snapshots[session]?.phase, .busy)
        guard case .turnCompleted(let completion) = store.apply(
            update(
                session: session,
                prompt: currentPrompt,
                occurredAt: boundary.addingTimeInterval(1)
            )
        ) else {
            return XCTFail("expected completion at or after the boundary")
        }
        XCTAssertEqual(completion.promptID, currentPrompt)
        XCTAssertEqual(completion.turnGeneration, 1)
    }

    func testExplicitPromptMatchWinsBeforeOlderUnresolvedTurn() throws {
        var store = GrokLifecycleStore()
        let session = try XCTUnwrap(GrokExternalSessionID("session-a"))
        let explicitB = try XCTUnwrap(GrokPromptID("prompt-b"))
        _ = store.apply(hook(.userPromptSubmit, session: session, prompt: nil))
        _ = store.apply(hook(.userPromptSubmit, session: session, prompt: explicitB))

        let effect = store.apply(update(session: session, prompt: explicitB))
        guard case .turnCompleted(let completion) = effect else {
            return XCTFail("explicit prompt match must win over an older unresolved turn")
        }
        XCTAssertEqual(completion.promptID, explicitB)
        XCTAssertEqual(completion.turnGeneration, 2)
        XCTAssertEqual(completion.snapshot.phase, .idle)
    }

    func testSameEventIDAcrossHookAndDurableUpdateIsNotCrossDeduplicated() throws {
        var store = GrokLifecycleStore()
        let session = try XCTUnwrap(GrokExternalSessionID("session-a"))
        let prompt = try XCTUnwrap(GrokPromptID("prompt-a"))
        let eventID = try XCTUnwrap(GrokEventID("event-a"))
        _ = store.apply(
            hook(
                .userPromptSubmit,
                session: session,
                prompt: prompt,
                eventID: eventID
            )
        )

        let completion = store.apply(
            update(
                session: session,
                prompt: prompt,
                eventID: eventID
            )
        )
        guard case .turnCompleted(let turn) = completion else {
            return XCTFail("hook and update event ID namespaces must remain separate")
        }
        XCTAssertEqual(turn.promptID, prompt)
        XCTAssertEqual(turn.snapshot.phase, .idle)
    }

    func testSessionStartIsIdentityOnlyAndSessionEndClears() throws {
        var store = GrokLifecycleStore()
        let session = try XCTUnwrap(GrokExternalSessionID("session-a"))
        let started = store.apply(hook(.sessionStart, session: session))
        XCTAssertEqual(changed(started)?.phase, .idle)
        XCTAssertEqual(changed(started)?.turnGeneration, 0)
        XCTAssertEqual(
            store.apply(hook(.sessionEnd, session: session)),
            .cleared(session)
        )
        XCTAssertNil(store.snapshots[session])
    }

    func testStopChannelClosedAndUnknownNotificationsDoNotChangePhase() throws {
        var store = GrokLifecycleStore()
        let session = try XCTUnwrap(GrokExternalSessionID("session-a"))
        let prompt = try XCTUnwrap(GrokPromptID("prompt-a"))
        _ = store.apply(hook(.userPromptSubmit, session: session, prompt: prompt))

        XCTAssertEqual(
            store.apply(
                hook(.stop, session: session, prompt: prompt, stopReason: "channel_closed")
            ),
            .unchanged
        )
        XCTAssertEqual(
            store.apply(
                hook(.notification, session: session, notificationType: "something_new")
            ),
            .unchanged
        )
        XCTAssertEqual(store.snapshots[session]?.phase, .busy)
    }

    func testPermissionAndAgentErrorAttentionRemainSeparateFromCompletion() throws {
        var store = GrokLifecycleStore()
        let session = try XCTUnwrap(GrokExternalSessionID("session-a"))
        let prompt = try XCTUnwrap(GrokPromptID("prompt-a"))
        _ = store.apply(hook(.userPromptSubmit, session: session, prompt: prompt))
        var effect = store.apply(
            hook(.notification, session: session, notificationType: "permission_prompt")
        )
        XCTAssertEqual(changed(effect)?.phase, .busy)
        XCTAssertEqual(changed(effect)?.attention, .permissionPrompt)

        effect = store.apply(hook(.stopFailure, session: session, prompt: prompt))
        XCTAssertEqual(changed(effect)?.phase, .failed)
        XCTAssertEqual(changed(effect)?.attention, .agentError)
    }

    func testPermissionStopOSCAndDurableCompletionEmitOnlyNativeWording() throws {
        var store = GrokLifecycleStore()
        let session = try XCTUnwrap(GrokExternalSessionID("session-a"))
        let prompt = try XCTUnwrap(GrokPromptID("prompt-a"))
        let key = GrokCompletionCorrelationKey(
            paneID: UUID(),
            sessionID: session,
            promptID: prompt,
            turnGeneration: 1
        )
        let candidate = GrokOSCCompletionCandidate(title: "Grok", body: "Done")
        var coordinator = GrokCompletionCoordinator()

        _ = store.apply(hook(.userPromptSubmit, session: session, prompt: prompt))
        _ = coordinator.beginTurn(key)
        let permission = store.apply(
            hook(.notification, session: session, notificationType: "permission_prompt")
        )
        XCTAssertEqual(changed(permission)?.attention, .permissionPrompt)

        let stopped = store.apply(
            hook(.stop, session: session, prompt: prompt, stopReason: "end_turn")
        )
        XCTAssertEqual(changed(stopped)?.phase, .finishing)
        XCTAssertNil(changed(stopped)?.attention)
        XCTAssertEqual(
            coordinator.observeOSCCompletion(
                candidate,
                for: key,
                phase: .finishing,
                observedAt: Date()
            ),
            .none
        )

        guard case .turnCompleted(let completion) = store.apply(
            update(session: session, prompt: prompt)
        ) else {
            return XCTFail("expected durable completion")
        }
        XCTAssertNil(completion.snapshot.attention)
        XCTAssertEqual(
            coordinator.observeDurableTurnCompleted(for: key, observedAt: Date()),
            .cancelFallbackAndEmitNative(key: key, candidate: candidate)
        )
    }

    func testOSCBeforeDurableCompletionSuppliesNativeWordingOnlyAfterCompletion() throws {
        let session = try XCTUnwrap(GrokExternalSessionID("session-a"))
        let prompt = try XCTUnwrap(GrokPromptID("prompt-a"))
        let key = GrokCompletionCorrelationKey(
            paneID: UUID(),
            sessionID: session,
            promptID: prompt,
            turnGeneration: 2
        )
        let candidate = GrokOSCCompletionCandidate(title: "Grok", body: "Done")
        var coordinator = GrokCompletionCoordinator()
        XCTAssertEqual(coordinator.beginTurn(key), .none)
        XCTAssertEqual(
            coordinator.observeOSCCompletion(
                candidate,
                for: key,
                phase: .busy,
                observedAt: Date()
            ),
            .none,
            "OSC is wording only and must not complete a turn"
        )
        XCTAssertEqual(
            coordinator.observeDurableTurnCompleted(for: key, observedAt: Date()),
            .cancelFallbackAndEmitNative(key: key, candidate: candidate)
        )
    }

    func testDurableCompletionSchedulesOnly350msGraceAndOSCReplacesFallback() throws {
        let key = try completionKey()
        let candidate = GrokOSCCompletionCandidate(title: "Native", body: "Finished")
        var coordinator = GrokCompletionCoordinator()
        _ = coordinator.beginTurn(key)
        let now = Date()
        XCTAssertEqual(
            coordinator.observeDurableTurnCompleted(for: key, observedAt: now),
            .scheduleFallback(
                key: key,
                deadline: now.addingTimeInterval(0.35)
            )
        )
        XCTAssertEqual(
            coordinator.fallbackDeadlineReached(
                for: key,
                at: now.addingTimeInterval(0.34)
            ),
            .none
        )
        XCTAssertEqual(
            coordinator.observeOSCCompletion(
                candidate,
                for: key,
                phase: .finishing,
                observedAt: now.addingTimeInterval(0.34)
            ),
            .cancelFallbackAndEmitNative(key: key, candidate: candidate)
        )
        XCTAssertEqual(
            coordinator.fallbackDeadlineReached(
                for: key,
                at: now.addingTimeInterval(1)
            ),
            .none,
            "the cancelled fallback cannot emit a duplicate banner"
        )
    }

    func testFallbackEmitsOnceAndLateOSCIsSuppressed() throws {
        let key = try completionKey()
        var coordinator = GrokCompletionCoordinator()
        _ = coordinator.beginTurn(key)
        let now = Date()
        _ = coordinator.observeDurableTurnCompleted(for: key, observedAt: now)
        XCTAssertEqual(
            coordinator.fallbackDeadlineReached(
                for: key,
                at: now.addingTimeInterval(0.35)
            ),
            .emitFallback(key: key)
        )
        XCTAssertEqual(
            coordinator.observeOSCCompletion(
                GrokOSCCompletionCandidate(title: "Late", body: "Late"),
                for: key,
                phase: .finishing,
                observedAt: now.addingTimeInterval(1)
            ),
            .none
        )
    }

    func testNewPromptCancelsOldFallbackAndOldEventsCannotMatch() throws {
        let oldKey = try completionKey()
        let newPrompt = try XCTUnwrap(GrokPromptID("prompt-new"))
        let newKey = GrokCompletionCorrelationKey(
            paneID: oldKey.paneID,
            sessionID: oldKey.sessionID,
            promptID: newPrompt,
            turnGeneration: oldKey.turnGeneration + 1
        )
        var coordinator = GrokCompletionCoordinator()
        _ = coordinator.beginTurn(oldKey)
        let now = Date()
        _ = coordinator.observeDurableTurnCompleted(for: oldKey, observedAt: now)
        XCTAssertEqual(
            coordinator.beginTurn(newKey),
            .cancelFallback(key: oldKey)
        )
        XCTAssertEqual(
            coordinator.observeDurableTurnCompleted(for: oldKey, observedAt: now),
            .none
        )
    }

    func testSessionEndAndPaneCloseCancelPendingFallback() throws {
        let first = try completionKey()
        let second = GrokCompletionCorrelationKey(
            paneID: UUID(),
            sessionID: first.sessionID,
            promptID: first.promptID,
            turnGeneration: first.turnGeneration
        )
        var coordinator = GrokCompletionCoordinator()
        _ = coordinator.beginTurn(first)
        _ = coordinator.beginTurn(second)
        let now = Date()
        _ = coordinator.observeDurableTurnCompleted(for: first, observedAt: now)
        _ = coordinator.observeDurableTurnCompleted(for: second, observedAt: now)
        let cancellationEffects = coordinator.cancelSession(first.sessionID)
        XCTAssertEqual(cancellationEffects.count, 2)
        XCTAssertTrue(cancellationEffects.contains(.cancelFallback(key: first)))
        XCTAssertTrue(cancellationEffects.contains(.cancelFallback(key: second)))

        let third = try completionKey()
        _ = coordinator.beginTurn(third)
        _ = coordinator.observeDurableTurnCompleted(for: third, observedAt: now)
        XCTAssertEqual(
            coordinator.cancelPane(third.paneID),
            .cancelFallback(key: third)
        )
    }

    func testOSCOutsideBusyOrFinishingIsIgnored() throws {
        let key = try completionKey()
        var coordinator = GrokCompletionCoordinator()
        _ = coordinator.beginTurn(key)
        XCTAssertEqual(
            coordinator.observeOSCCompletion(
                GrokOSCCompletionCandidate(title: "Native", body: "Done"),
                for: key,
                phase: .idle,
                observedAt: Date()
            ),
            .none
        )
    }

    func testOSCAfterGraceDoesNotWinIfFallbackTimerIsDelayed() throws {
        let key = try completionKey()
        let now = Date()
        var coordinator = GrokCompletionCoordinator()
        _ = coordinator.beginTurn(key)
        _ = coordinator.observeDurableTurnCompleted(for: key, observedAt: now)

        XCTAssertEqual(
            coordinator.observeOSCCompletion(
                GrokOSCCompletionCandidate(title: "Late", body: "Late"),
                for: key,
                phase: .finishing,
                observedAt: now.addingTimeInterval(0.351)
            ),
            .none
        )
        XCTAssertEqual(
            coordinator.fallbackDeadlineReached(
                for: key,
                at: now.addingTimeInterval(0.351)
            ),
            .emitFallback(key: key)
        )
    }

    private func hook(
        _ name: GrokHookEventName,
        session: GrokExternalSessionID,
        prompt: GrokPromptID? = nil,
        stopReason: String? = nil,
        notificationType: String? = nil,
        eventID: GrokEventID? = nil,
        replayBoundary: Date? = nil
    ) -> GrokHookEvent {
        GrokHookEvent(
            name: name,
            tty: "/dev/ttys001",
            sessionID: session,
            promptID: prompt,
            stopReason: stopReason,
            notificationType: notificationType,
            eventID: eventID,
            timestamp: Date(),
            replayBoundary: replayBoundary,
            homeGeneration: generation
        )
    }

    private func update(
        session: GrokExternalSessionID,
        prompt: GrokPromptID,
        eventID: GrokEventID? = nil,
        occurredAt: Date? = nil
    ) -> GrokSessionUpdate {
        GrokSessionUpdate(
            sessionID: session,
            promptID: prompt,
            stopReason: "end_turn",
            eventID: eventID,
            occurredAt: occurredAt,
            homeGeneration: generation
        )
    }

    private func changed(_ effect: GrokLifecycleEffect) -> GrokLifecycleSnapshot? {
        switch effect {
        case .changed(let snapshot):
            return snapshot
        case .turnCompleted(let completion):
            return completion.snapshot
        case .unchanged, .cleared:
            return nil
        }
    }

    private func completionKey() throws -> GrokCompletionCorrelationKey {
        GrokCompletionCorrelationKey(
            paneID: UUID(),
            sessionID: try XCTUnwrap(GrokExternalSessionID("session-a")),
            promptID: try XCTUnwrap(GrokPromptID("prompt-a")),
            turnGeneration: 2
        )
    }

    private func canonicalTemporaryDirectory() -> URL {
        let temporaryPath = FileManager.default.temporaryDirectory.path
        let canonicalPath = temporaryPath.hasPrefix("/var/")
            ? "/private\(temporaryPath)"
            : temporaryPath
        return URL(fileURLWithPath: canonicalPath, isDirectory: true)
    }

    private func updateEnvelope(
        timestamp: UInt64?,
        promptID: String,
        agentTimestampMilliseconds: Int64? = nil
    ) -> String {
        let timestampField = timestamp.map { #""timestamp":\#($0),"# } ?? ""
        let metaField = agentTimestampMilliseconds.map {
            #","_meta":{"agentTimestampMs":\#($0)}"#
        } ?? ""
        return "{\(timestampField)\"method\":\"_x.ai/session/update\","
            + "\"params\":{\"sessionId\":\"session-a\","
            + "\"update\":{\"sessionUpdate\":\"turn_completed\","
            + "\"prompt_id\":\"\(promptID)\",\"stop_reason\":\"end_turn\"}"
            + "\(metaField)}}"
    }

    private func fractionalRFC3339Date(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value)
    }

    private func append(_ data: Data, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        try handle.close()
    }
}

private extension Data {
    func replacingOccurrences(of target: Data, with replacement: Data) -> Data {
        guard let range = range(of: target) else { return self }
        var copy = self
        copy.replaceSubrange(range, with: replacement)
        return copy
    }
}
