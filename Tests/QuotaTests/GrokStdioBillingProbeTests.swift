import Foundation
import XCTest
@testable import Nusto

final class GrokStdioBillingProbeTests: XCTestCase {
    func testInitializeRequiresTopLevelGrokShellMarker() {
        XCTAssertTrue(
            GrokBillingWireDecoder.isOfficialGrokShell(
                Data(#"{"result":{"_meta":{"grokShell":true}}}"#.utf8)
            )
        )
        XCTAssertFalse(
            GrokBillingWireDecoder.isOfficialGrokShell(
                Data(#"{"result":{"agentCapabilities":{"_meta":{"grokShell":true}}}}"#.utf8)
            )
        )
        XCTAssertFalse(
            GrokBillingWireDecoder.isOfficialGrokShell(
                Data(#"{"result":{"_meta":{"grokShell":false}}}"#.utf8)
            )
        )
    }

    func testInitializeErrorClassificationUsesOnlyOfficialCodes() {
        XCTAssertEqual(
            decodeInitializeError(code: -32_000, message: "anything"),
            .unauthenticated
        )
        XCTAssertEqual(
            decodeInitializeError(code: -32_601, message: "anything"),
            .unsupported
        )
        XCTAssertEqual(
            decodeInitializeError(code: 500, message: "Authentication required"),
            .unavailable,
            "message text must not be used to infer authentication state"
        )
    }

    func testBillingDecoderProjectsOnlyPercentAndCurrentPeriod() throws {
        let observedAt = Date(timeIntervalSince1970: 123)
        let response = Data(
            """
            {
              "result":{
                "config":{
                  "creditUsagePercent":42.5,
                  "currentPeriod":{
                    "type":"USAGE_PERIOD_TYPE_WEEKLY",
                    "start":"2025-04-01T00:00:00Z",
                    "end":"2025-04-08T00:00:00Z"
                  },
                  "monthlyLimit":999,
                  "used":123,
                  "onDemand":{"balance":"PRIVATE"},
                  "subscriptionTier":"PRIVATE"
                },
                "history":[{"prompt":"PRIVATE"}]
              }
            }
            """.utf8
        )
        guard case .value(let snapshot) =
            GrokBillingWireDecoder.decodeBillingResponse(response, observedAt: observedAt)
        else {
            return XCTFail("expected normalized billing snapshot")
        }
        XCTAssertEqual(snapshot.observedAt, observedAt)
        XCTAssertEqual(snapshot.isStale, false)
        let period = try XCTUnwrap(snapshot.periods.first)
        XCTAssertEqual(period.kind, "weekly")
        XCTAssertEqual(period.usedPercentage, 42.5)
        XCTAssertEqual(
            period.startsAt,
            ISO8601DateFormatter().date(from: "2025-04-01T00:00:00Z")
        )
        XCTAssertEqual(
            period.resetsAt,
            ISO8601DateFormatter().date(from: "2025-04-08T00:00:00Z")
        )
    }

    func testMissingTimesRemainNilAndInvalidTimesAreNotInferred() throws {
        for currentPeriod in [
            #"{"type":"USAGE_PERIOD_TYPE_WEEKLY"}"#,
            #"{"type":"USAGE_PERIOD_TYPE_WEEKLY","start":"next Tuesday","end":"2025-04-08"}"#,
            #"{"type":"USAGE_PERIOD_TYPE_WEEKLY","start":"2025-02-31T00:00:00Z","end":"2025-02-30T00:00:00Z"}"#,
        ] {
            let response = Data(
                #"{"result":{"config":{"creditUsagePercent":20,"currentPeriod":\#(currentPeriod)}}}"#
                    .utf8
            )
            guard case .value(let snapshot) =
                GrokBillingWireDecoder.decodeBillingResponse(response, observedAt: Date())
            else {
                return XCTFail("period without valid timestamps should remain usable")
            }
            let period = try XCTUnwrap(snapshot.periods.first)
            XCTAssertNil(period.startsAt)
            XCTAssertNil(period.resetsAt)
        }
    }

    func testMissingPercentOrPeriodTypeIsUnavailable() {
        for json in [
            #"{"result":{"config":{"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY"}}}}"#,
            #"{"result":{"config":{"creditUsagePercent":20,"currentPeriod":{}}}}"#,
            #"{"result":{"config":{"creditUsagePercent":20}}}"#,
            #"{"result":{"config":{"creditUsagePercent":-1,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY"}}}}"#,
            #"{"result":{"config":{"creditUsagePercent":101,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY"}}}}"#,
            #"{"result":{"config":{"creditUsagePercent":20,"currentPeriod":{"type":"每周"}}}}"#,
        ] {
            XCTAssertEqual(
                GrokBillingWireDecoder.decodeBillingResponse(
                    Data(json.utf8),
                    observedAt: Date()
                ),
                .unavailable
            )
        }
    }

    func testRPCErrorClassificationUsesOnlyOfficialCodes() {
        XCTAssertEqual(
            decodeError(code: -32_000, message: "anything"),
            .unauthenticated
        )
        XCTAssertEqual(
            decodeError(code: -32_601, message: "anything"),
            .unsupported
        )
        XCTAssertEqual(
            decodeError(code: 500, message: "Authentication required"),
            .unavailable,
            "message text must not be used to infer authentication state"
        )
    }

    func testStdioProbeUsesInitializeThenBillingWithoutRealNetwork() async throws {
        let fixture = try makeFakeGrok(
            initializeResponse: #"{"jsonrpc":"2.0","id":1,"result":{"_meta":{"grokShell":true}}}"#,
            billingResponse: #"{"jsonrpc":"2.0","id":2,"result":{"config":{"creditUsagePercent":37,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","start":"2025-04-01T00:00:00Z","end":"2025-04-08T00:00:00Z"}}}}"#
        )
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let probe = GrokStdioBillingProbe(now: { Date(timeIntervalSince1970: 10) })

        let result = try await probe.fetch(home: fixture.home, timeout: 2)

        guard case .value(let snapshot) = result else {
            return XCTFail("expected fake ACP billing result")
        }
        XCTAssertEqual(snapshot.periods.first?.usedPercentage, 37)
        let requests = try String(contentsOf: fixture.requestsURL, encoding: .utf8)
            .split(separator: "\n")
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(requests[0].contains(#""method":"initialize""#))
        XCTAssertTrue(requests[1].contains(#""method":"x.ai/billing""#))
        XCTAssertFalse(requests[1].contains("always-approve"))
    }

    func testStdioProbeDoesNotCallBillingWithoutGrokShellCapability() async throws {
        let fixture = try makeFakeGrok(
            initializeResponse: #"{"jsonrpc":"2.0","id":1,"result":{"_meta":{"grokShell":false}}}"#,
            billingResponse: #"{"jsonrpc":"2.0","id":2,"result":{}}"#
        )
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let result = try await GrokStdioBillingProbe().fetch(
            home: fixture.home,
            timeout: 2
        )

        XCTAssertEqual(result, .unsupported)
        let requests = try String(contentsOf: fixture.requestsURL, encoding: .utf8)
            .split(separator: "\n")
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(requests[0].contains(#""method":"initialize""#))
    }

    func testStdioProbeMapsEarlyClosedStdinToUnavailableWithoutSIGPIPE() async throws {
        let fixture = try makeFakeGrok(scriptBody: "exit 0\n")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let result = try await GrokStdioBillingProbe().fetch(
            home: fixture.home,
            timeout: 2
        )

        XCTAssertEqual(result, .unavailable)
    }

    func testSafeWriteThrowsForClosedPipeWithoutTerminatingTestHost() throws {
        let pipe = Pipe()
        try pipe.fileHandleForReading.close()
        defer { try? pipe.fileHandleForWriting.close() }

        XCTAssertThrowsError(
            try GrokStdioBillingProbe.write(
                Data("request\n".utf8),
                to: pipe.fileHandleForWriting
            )
        )
    }

    func testStopKillsTermResistantDescendantAfterLeaderExits() throws {
        let root = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("nusto-grok-process-group-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let childPIDURL = root.appendingPathComponent("child.pid")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [
            "-e",
            """
            my $pid = fork();
            die "fork failed" unless defined $pid;
            if ($pid == 0) {
                $SIG{TERM} = 'IGNORE';
                $SIG{HUP} = 'IGNORE';
                open(my $fh, '>', $ARGV[0]) or die "pid file";
                print $fh "$$\\n";
                close($fh);
                sleep 60;
                exit 0;
            }
            sleep 1;
            exit 0;
            """,
            childPIDURL.path,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let processGroupID = process.processIdentifier
        XCTAssertEqual(Darwin.getpgid(processGroupID), processGroupID)
        guard let childPID = waitForPID(in: childPIDURL, timeout: 1) else {
            GrokStdioBillingProbe.stop(process, processGroupID: processGroupID)
            return XCTFail("descendant did not publish its PID")
        }
        defer { _ = Darwin.kill(childPID, SIGKILL) }

        let leaderDeadline = Date().addingTimeInterval(2)
        while process.isRunning, Date() < leaderDeadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertFalse(process.isRunning)
        XCTAssertEqual(Darwin.kill(childPID, 0), 0)

        GrokStdioBillingProbe.stop(process, processGroupID: processGroupID)

        let childDeadline = Date().addingTimeInterval(2)
        while Darwin.kill(childPID, 0) == 0, Date() < childDeadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        errno = 0
        XCTAssertEqual(Darwin.kill(childPID, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    private func decodeError(code: Int, message: String) -> GrokBillingProbeResult {
        GrokBillingWireDecoder.decodeBillingResponse(
            Data(
                #"{"error":{"code":\#(code),"message":"\#(message)","data":"PRIVATE"}}"#.utf8
            ),
            observedAt: Date()
        )
    }

    private func decodeInitializeError(
        code: Int,
        message: String
    ) -> GrokBillingWireDecoder.InitializeOutcome {
        GrokBillingWireDecoder.decodeInitializeResponse(
            Data(
                #"{"error":{"code":\#(code),"message":"\#(message)","data":"PRIVATE"}}"#.utf8
            )
        )
    }

    private func makeFakeGrok(
        initializeResponse: String,
        billingResponse: String
    ) throws -> (
        root: URL,
        home: GrokHomeSelection,
        requestsURL: URL
    ) {
        let root = canonicalTemporaryDirectory()
            .appendingPathComponent("nusto-fake-grok-\(UUID())", isDirectory: true)
        let homeURL = root.appendingPathComponent(".grok", isDirectory: true)
        let bin = homeURL.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let requestsURL = root.appendingPathComponent("requests.jsonl")
        let scriptURL = bin.appendingPathComponent("grok")
        let script = """
        #!/bin/zsh
        read first
        print -r -- "$first" >> \(shellQuote(requestsURL.path))
        print -r -- \(shellQuote(initializeResponse))
        if read second; then
          print -r -- "$second" >> \(shellQuote(requestsURL.path))
          print -r -- \(shellQuote(billingResponse))
        fi
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: scriptURL.path
        )
        return (
            root,
            GrokHomeSelection(
                url: homeURL,
                source: .settingsOverride,
                generation: UUID()
            ),
            requestsURL
        )
    }

    private func makeFakeGrok(scriptBody: String) throws -> (
        root: URL,
        home: GrokHomeSelection,
        requestsURL: URL
    ) {
        let root = canonicalTemporaryDirectory()
            .appendingPathComponent("nusto-fake-grok-\(UUID())", isDirectory: true)
        let homeURL = root.appendingPathComponent(".grok", isDirectory: true)
        let bin = homeURL.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let requestsURL = root.appendingPathComponent("requests.jsonl")
        let scriptURL = bin.appendingPathComponent("grok")
        try "#!/bin/zsh\n\(scriptBody)".write(
            to: scriptURL,
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: scriptURL.path
        )
        return (
            root,
            GrokHomeSelection(
                url: homeURL,
                source: .settingsOverride,
                generation: UUID()
            ),
            requestsURL
        )
    }

    private func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private func waitForPID(in url: URL, timeout: TimeInterval) -> pid_t? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let text = try? String(contentsOf: url, encoding: .utf8),
               let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
               pid > 1 {
                return pid
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return nil
    }

    private func canonicalTemporaryDirectory() -> URL {
        let path = FileManager.default.temporaryDirectory.path
        return URL(
            fileURLWithPath: path.hasPrefix("/var/") ? "/private\(path)" : path,
            isDirectory: true
        )
    }
}
