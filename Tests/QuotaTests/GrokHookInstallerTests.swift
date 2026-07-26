import Foundation
import XCTest
@testable import Nusto

final class GrokHookInstallerTests: XCTestCase {
    private var root: URL!
    private var grokHomeURL: URL!
    private var scripts: URL!
    private var runtime: URL!
    private var installer: GrokHookInstaller!

    override func setUpWithError() throws {
        root = canonicalTemporaryDirectory()
            .appendingPathComponent("nusto-grok-hook-\(UUID())", isDirectory: true)
        grokHomeURL = root.appendingPathComponent(".grok", isDirectory: true)
        scripts = root.appendingPathComponent("scripts", isDirectory: true)
        runtime = root.appendingPathComponent("runtime", isDirectory: true)
        try FileManager.default.createDirectory(
            at: grokHomeURL,
            withIntermediateDirectories: true
        )
        installer = GrokHookInstaller(
            grokHome: GrokHomeSelection(
                url: grokHomeURL,
                source: .settingsOverride,
                generation: UUID()
            ),
            scriptDirectory: scripts,
            runtimeDirectory: runtime
        )
    }

    override func tearDownWithError() throws {
        if let root {
            try? FileManager.default.removeItem(at: root)
        }
    }

    func testInstallWritesOwnedHookFileAndExecutableSanitizer() throws {
        try installer.install()

        XCTAssertTrue(installer.isInstalled)
        XCTAssertEqual(permissions(installer.hookURL), 0o600)
        XCTAssertEqual(permissions(installer.scriptURL), 0o755)

        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: installer.hookURL))
                as? [String: Any]
        )
        XCTAssertEqual(root[GrokHookInstaller.ownerKey] as? Bool, true)
        XCTAssertEqual(
            root[GrokHookInstaller.ownerVersionKey] as? Int,
            GrokHookInstaller.ownerVersion
        )
        XCTAssertEqual(
            root[GrokHookInstaller.ownerGenerationKey] as? String,
            installer.grokHome.generation.uuidString.lowercased()
        )
        XCTAssertEqual(
            root[GrokHookInstaller.ownerEventPathKey] as? String,
            installer.eventURL.path
        )
        XCTAssertEqual(
            root[GrokHookInstaller.ownerScriptPathKey] as? String,
            installer.scriptURL.path
        )
        XCTAssertEqual(
            (root[GrokHookInstaller.ownerScriptHashKey] as? String)?.count,
            64
        )
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        XCTAssertEqual(Set(hooks.keys), Set(GrokHookInstaller.trackedEvents))
        for event in GrokHookInstaller.trackedEvents {
            let groups = try XCTUnwrap(hooks[event] as? [[String: Any]])
            let handlers = try XCTUnwrap(groups.first?["hooks"] as? [[String: Any]])
            let handler = try XCTUnwrap(handlers.first)
            XCTAssertEqual(handler["type"] as? String, "command")
            XCTAssertEqual(handler["timeout"] as? Int, 2)
            let env = try XCTUnwrap(handler["env"] as? [String: String])
            XCTAssertEqual(env["NUSTO_GROK_EVENT"], event)
            XCTAssertEqual(env["NUSTO_GROK_EVENT_FILE"], installer.eventURL.path)
            XCTAssertEqual(env["NUSTO_GROK_RUNTIME_DIR"], installer.runtimeDirectory.path)
        }

        let script = try String(contentsOf: installer.scriptURL, encoding: .utf8)
        XCTAssertFalse(script.contains(#""payload""#))
        XCTAssertFalse(script.contains("lastAssistantMessage"))
        XCTAssertFalse(script.contains("errorDetails"))
    }

    func testInstallIsIdempotentAndDoesNotTouchForeignHookFiles() throws {
        let hookDirectory = grokHomeURL.appendingPathComponent("hooks", isDirectory: true)
        try FileManager.default.createDirectory(at: hookDirectory, withIntermediateDirectories: true)
        let foreign = hookDirectory.appendingPathComponent("team-policy.json")
        let foreignData = Data(#"{"hooks":{"PreToolUse":[]}}"#.utf8)
        try foreignData.write(to: foreign)

        try installer.install()
        let first = try Data(contentsOf: installer.hookURL)
        try installer.install()
        XCTAssertEqual(try Data(contentsOf: installer.hookURL), first)
        XCTAssertEqual(try Data(contentsOf: foreign), foreignData)
    }

    func testInstallRemovesOnlyEventFileReferencedByPreviousOwnedGeneration() throws {
        try installer.install()
        let oldEventURL = installer.eventURL
        try Data("old\n".utf8).write(to: oldEventURL)
        let unrelatedValidEvent = runtime.appendingPathComponent(
            "\(GrokHookInstaller.eventFilePrefix)\(UUID().uuidString.lowercased()).jsonl"
        )
        let lookalike = runtime.appendingPathComponent("grok-events-not-a-uuid.jsonl")
        try Data("keep\n".utf8).write(to: unrelatedValidEvent)
        try Data("keep\n".utf8).write(to: lookalike)
        // Simulate a crashed previous process: its advisory lock is released,
        // while its owned hook and event remain for exact recovery.
        installer = nil

        let replacement = GrokHookInstaller(
            grokHome: GrokHomeSelection(
                url: grokHomeURL,
                source: .settingsOverride,
                generation: UUID()
            ),
            scriptDirectory: scripts,
            runtimeDirectory: runtime
        )
        try replacement.install()

        XCTAssertFalse(FileManager.default.fileExists(atPath: oldEventURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedValidEvent.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: lookalike.path))
        XCTAssertTrue(replacement.isInstalled)
    }

    func testSecondLiveInstallerCannotReplaceActiveGeneration() throws {
        try installer.install()
        let hookData = try Data(contentsOf: installer.hookURL)
        let second = GrokHookInstaller(
            grokHome: GrokHomeSelection(
                url: grokHomeURL,
                source: .settingsOverride,
                generation: UUID()
            ),
            scriptDirectory: scripts,
            runtimeDirectory: runtime
        )

        XCTAssertThrowsError(try second.install()) { error in
            XCTAssertEqual(error as? GrokHookInstallError, .activeInstance)
        }
        XCTAssertEqual(try Data(contentsOf: installer.hookURL), hookData)
        XCTAssertTrue(installer.isInstalled)
    }

    func testStaleInstallerCannotRemoveNewGenerationFiles() throws {
        let stale = GrokHookInstaller(
            grokHome: GrokHomeSelection(
                url: grokHomeURL,
                source: .settingsOverride,
                generation: UUID()
            ),
            scriptDirectory: scripts,
            runtimeDirectory: runtime
        )
        try installer.install()

        try stale.uninstall()

        XCTAssertTrue(installer.isInstalled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: installer.scriptURL.path))
    }

    func testUninstallRemovesOnlyNustoOwnedFiles() throws {
        let foreign = grokHomeURL
            .appendingPathComponent("hooks", isDirectory: true)
            .appendingPathComponent("foreign.json")
        try FileManager.default.createDirectory(
            at: foreign.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("{}".utf8).write(to: foreign)
        try installer.install()
        try Data().write(to: installer.eventURL)

        try installer.uninstall()

        XCTAssertFalse(FileManager.default.fileExists(atPath: installer.hookURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: installer.scriptURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: installer.eventURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))
    }

    func testInstallRefusesForeignFileAtOwnedHookPath() throws {
        try FileManager.default.createDirectory(
            at: installer.hookDirectory,
            withIntermediateDirectories: true
        )
        let foreignData = Data(#"{"hooks":{"SessionStart":[]}}"#.utf8)
        try foreignData.write(to: installer.hookURL)

        XCTAssertThrowsError(try installer.install()) { error in
            guard case GrokHookInstallError.foreignHookFile = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: installer.hookURL), foreignData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: installer.scriptURL.path))
    }

    func testUninstallPreservesForeignReplacementAtOwnedHookPath() throws {
        try installer.install()
        let foreignData = Data(#"{"hooks":{"SessionStart":[]}}"#.utf8)
        try foreignData.write(to: installer.hookURL, options: .atomic)

        try installer.uninstall()

        XCTAssertEqual(try Data(contentsOf: installer.hookURL), foreignData)
        XCTAssertTrue(FileManager.default.fileExists(atPath: installer.scriptURL.path))
    }

    func testInstallRejectsHomeReplacedBySymlinkAfterSelection() throws {
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        let movedHome = root.appendingPathComponent("moved-home", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: grokHomeURL, to: movedHome)
        try FileManager.default.createSymbolicLink(
            at: grokHomeURL,
            withDestinationURL: outside
        )

        XCTAssertThrowsError(try installer.install()) { error in
            XCTAssertEqual(
                error as? GrokHomeResolutionError,
                .symbolicLink(grokHomeURL.path)
            )
        }
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: outside.appendingPathComponent("hooks").path
            )
        )
    }

    func testSanitizerWritesOnlyWhitelistedMetadataWith0600Permissions() throws {
        try installer.install()

        let input = Data(
            """
            {
              "hookEventName": "stop",
              "sessionId": "session-1",
              "promptId": "prompt-2",
              "reason": "end_turn",
              "notificationType": "permission_prompt",
              "eventId": "event-3",
              "timestamp": "2026-07-26T00:00:00.123Z",
              "lastAssistantMessage": "DO-NOT-PERSIST-THIS",
              "toolInput": {"secret": "ALSO-PRIVATE"}
            }
            """.utf8
        )
        let process = Process()
        process.executableURL = installer.scriptURL
        process.environment = ProcessInfo.processInfo.environment.merging([
            "NUSTO_GROK_EVENT": "Stop",
            "NUSTO_GROK_EVENT_FILE": installer.eventURL.path,
            "NUSTO_GROK_RUNTIME_DIR": installer.runtimeDirectory.path,
            "GROK_SESSION_ID": "runner-session",
        ]) { _, new in new }
        let stdin = Pipe()
        process.standardInput = stdin
        try process.run()
        stdin.fileHandleForWriting.write(input)
        try stdin.fileHandleForWriting.close()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        let data = try Data(contentsOf: installer.eventURL)
        let line = try XCTUnwrap(String(data: data, encoding: .utf8)?
            .split(separator: "\n").first)
        let event = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        )
        XCTAssertEqual(
            Set(event.keys),
            Set([
                "event", "source", "tty", "session_id", "prompt_id",
                "stop_reason", "notification_type", "event_id",
                "occurred_at", "ts",
            ])
        )
        XCTAssertEqual(event["event"] as? String, "Stop")
        XCTAssertEqual(event["source"] as? String, "grok")
        XCTAssertEqual(event["session_id"] as? String, "session-1")
        XCTAssertEqual(event["prompt_id"] as? String, "prompt-2")
        XCTAssertEqual(event["stop_reason"] as? String, "end_turn")
        XCTAssertEqual(event["notification_type"] as? String, "permission_prompt")
        XCTAssertEqual(event["event_id"] as? String, "event-3")
        XCTAssertEqual(
            event["occurred_at"] as? String,
            "2026-07-26T00:00:00.123Z"
        )
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("DO-NOT-PERSIST-THIS"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("ALSO-PRIVATE"))
        XCTAssertEqual(permissions(installer.eventURL), 0o600)
    }

    func testSanitizerReadsDelayedMultiWriteJSONThroughEOF() throws {
        try installer.install()
        let first = Data(
            #"{"sessionId":"session-split","promptId":"prompt-split","#.utf8
        )
        let second = Data(
            #""timestamp":"2026-07-26T00:00:00.123Z"}"#.utf8
        )
        let process = Process()
        process.executableURL = installer.scriptURL
        process.environment = ProcessInfo.processInfo.environment.merging([
            "NUSTO_GROK_EVENT": "UserPromptSubmit",
            "NUSTO_GROK_EVENT_FILE": installer.eventURL.path,
            "NUSTO_GROK_RUNTIME_DIR": installer.runtimeDirectory.path,
            "GROK_SESSION_ID": "runner-session",
        ]) { _, new in new }
        let stdin = Pipe()
        process.standardInput = stdin
        try process.run()
        stdin.fileHandleForWriting.write(first)
        Thread.sleep(forTimeInterval: 0.1)
        stdin.fileHandleForWriting.write(second)
        try stdin.fileHandleForWriting.close()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        let line = try XCTUnwrap(
            String(contentsOf: installer.eventURL, encoding: .utf8)
                .split(separator: "\n")
                .first
        )
        let event = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        )
        XCTAssertEqual(event["session_id"] as? String, "session-split")
        XCTAssertEqual(event["prompt_id"] as? String, "prompt-split")
        XCTAssertEqual(
            event["occurred_at"] as? String,
            "2026-07-26T00:00:00.123Z"
        )
    }

    func testSanitizerRotatesBoundedEventFileBeforeAppendingLatestEvent() throws {
        try installer.install()
        try Data(repeating: 0x78, count: 4 * 1_024 * 1_024)
            .write(to: installer.eventURL)
        let process = Process()
        process.executableURL = installer.scriptURL
        process.environment = ProcessInfo.processInfo.environment.merging([
            "NUSTO_GROK_EVENT": "SessionStart",
            "NUSTO_GROK_EVENT_FILE": installer.eventURL.path,
            "NUSTO_GROK_RUNTIME_DIR": installer.runtimeDirectory.path,
            "GROK_SESSION_ID": "latest-session",
        ]) { _, new in new }
        let stdin = Pipe()
        process.standardInput = stdin
        try process.run()
        try stdin.fileHandleForWriting.close()
        process.waitUntilExit()

        XCTAssertEqual(process.terminationStatus, 0)
        let data = try Data(contentsOf: installer.eventURL)
        XCTAssertLessThan(data.count, 16 * 1_024)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("latest-session"))
        XCTAssertEqual(permissions(installer.eventURL), 0o600)
    }

    func testClaudeCompatibilityHookHasGrokRunnerGuard() {
        XCTAssertTrue(ClaudeHookInstaller.scriptBody.contains("GROK_HOOK_EVENT"))
    }

    private func permissions(_ url: URL) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func canonicalTemporaryDirectory() -> URL {
        let path = FileManager.default.temporaryDirectory.path
        return URL(
            fileURLWithPath: path.hasPrefix("/var/") ? "/private\(path)" : path,
            isDirectory: true
        )
    }
}
