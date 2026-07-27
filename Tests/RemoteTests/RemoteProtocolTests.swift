import XCTest
@testable import Nusto

final class RemoteProtocolTests: XCTestCase {
    func testRegisterRequestEncodesProtocolShape() throws {
        let body = RemoteRegisterRequest(
            deviceLabel: "Quying MacBook Pro",
            publicKey: "nusto-v1-local",
            capabilities: .macDefaults
        )

        let encoded = try JSONEncoder.remoteProtocol.encode(body)
        let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        let capabilities = object?["capabilities"] as? [String: Any]

        XCTAssertNil(object?["invite_token"])
        XCTAssertEqual(object?["device_label"] as? String, "Quying MacBook Pro")
        XCTAssertEqual(object?["public_key"] as? String, "nusto-v1-local")
        XCTAssertEqual(capabilities?["terminal_sessions"] as? Bool, true)
        XCTAssertEqual(capabilities?["release_check"] as? Bool, true)
        XCTAssertEqual(capabilities?["input_actions"] as? [String], ["text", "enter", "stop", "escape", "arrow_up", "arrow_down", "arrow_left", "arrow_right"])
    }

    func testSessionListReplaceEncodesAIOnlyCapabilities() throws {
        let event = RemoteOutboundEvent(
            type: "session.list.replace",
            requestId: "req_list",
            payload: RemoteSessionListReplace(sessions: [
                RemoteSessionDescriptor(
                    sessionId: "pane_ABC",
                    title: "Claude",
                    kind: .claudeCode,
                    status: .waiting,
                    lastActiveAt: "2026-05-04T00:00:00.000Z",
                    capabilities: [.text, .enter, .escape],
                    workspaceName: nil,
                    cwd: nil,
                    tabName: nil
                )
            ])
        )

        let data = try JSONEncoder.remoteProtocol.encode(event)
        let decoded = try JSONDecoder.remoteProtocol.decode(RemoteOutboundEvent<RemoteSessionListReplace>.self, from: data)

        XCTAssertEqual(decoded.type, "session.list.replace")
        XCTAssertEqual(decoded.requestId, "req_list")
        XCTAssertEqual(decoded.payload.sessions.first?.sessionId, "pane_ABC")
        XCTAssertEqual(decoded.payload.sessions.first?.capabilities, [.text, .enter, .escape])
    }

    func testSessionDescriptorEncodesWorkspaceAndCwd() throws {
        let descriptor = RemoteSessionDescriptor(
            sessionId: "pane_abc",
            title: "Claude",
            kind: .claudeCode,
            status: .waiting,
            lastActiveAt: "2026-05-07T00:00:00.000Z",
            capabilities: [.text, .enter, .escape],
            workspaceName: "nusto",
            cwd: "~/work/gitlab/nusto",
            tabName: nil
        )

        let data = try JSONEncoder.remoteProtocol.encode(descriptor)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]

        XCTAssertEqual(object?["workspace_name"] as? String, "nusto")
        XCTAssertEqual(object?["cwd"] as? String, "~/work/gitlab/nusto")
    }

    func testSessionDescriptorOmitsWorkspaceAndCwdWhenNil() throws {
        let descriptor = RemoteSessionDescriptor(
            sessionId: "pane_abc",
            title: "Claude",
            kind: .claudeCode,
            status: .waiting,
            lastActiveAt: "2026-05-07T00:00:00.000Z",
            capabilities: [.text, .enter, .escape],
            workspaceName: nil,
            cwd: nil,
            tabName: nil
        )

        let data = try JSONEncoder.remoteProtocol.encode(descriptor)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]

        XCTAssertNil(object?["workspace_name"])
        XCTAssertNil(object?["cwd"])
    }

    func testSessionDescriptorEncodesTabNameAndOmitsItWhenNil() throws {
        let descriptor = RemoteSessionDescriptor(
            sessionId: "pane_abc",
            title: "Claude",
            kind: .claudeCode,
            status: .waiting,
            lastActiveAt: "2026-07-27T00:00:00.000Z",
            capabilities: [.text, .enter],
            workspaceName: nil,
            cwd: nil,
            tabName: "Refactor auth"
        )

        let data = try JSONEncoder.remoteProtocol.encode(descriptor)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(object?["tab_name"] as? String, "Refactor auth")

        let withoutTab = RemoteSessionDescriptor(
            sessionId: "pane_abc",
            title: "Claude",
            kind: .claudeCode,
            status: .waiting,
            lastActiveAt: "2026-07-27T00:00:00.000Z",
            capabilities: [.text, .enter],
            workspaceName: nil,
            cwd: nil,
            tabName: nil
        )
        let withoutData = try JSONEncoder.remoteProtocol.encode(withoutTab)
        let withoutObject = try JSONSerialization.jsonObject(with: withoutData) as? [String: Any]
        XCTAssertNil(withoutObject?["tab_name"])
    }

    func testSkillListReplaceEncodesSnakeCaseShape() throws {
        let event = RemoteOutboundEvent(
            type: "skill.list.replace",
            requestId: "req_skills_1",
            payload: RemoteSkillListReplace(skillsBySession: [
                RemoteSessionSkillList(
                    sessionId: "pane_abc",
                    skills: [
                        RemoteSkillDescriptor(
                            name: "commit",
                            description: "Create a git commit",
                            source: "/Users/x/.claude/skills/commit/SKILL.md"
                        ),
                        RemoteSkillDescriptor(
                            name: "nodesc",
                            description: nil,
                            source: "/Users/x/.agents/skills/nodesc/SKILL.md"
                        ),
                    ]
                )
            ])
        )

        let data = try JSONEncoder.remoteProtocol.encode(event)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let payload = object?["payload"] as? [String: Any]
        let bySession = payload?["skills_by_session"] as? [[String: Any]]
        let skills = bySession?.first?["skills"] as? [[String: Any]]

        XCTAssertEqual(object?["type"] as? String, "skill.list.replace")
        XCTAssertEqual(bySession?.first?["session_id"] as? String, "pane_abc")
        XCTAssertEqual(skills?.first?["name"] as? String, "commit")
        XCTAssertEqual(skills?.first?["description"] as? String, "Create a git commit")
        XCTAssertEqual(skills?.first?["source"] as? String, "/Users/x/.claude/skills/commit/SKILL.md")
        XCTAssertNil(skills?.last?["description"])
    }

    func testScreenReplaceEncodesSnakeCaseAndPlainFormat() throws {
        let event = RemoteOutboundEvent(
            type: "session.screen.replace",
            requestId: "req_screen_pane_abc_42",
            payload: RemoteSessionScreenReplace(
                sessionId: "pane_abc",
                seq: 42,
                format: .plain,
                data: "red",
                cols: 96,
                rows: 32
            )
        )

        let data = try JSONEncoder.remoteProtocol.encode(event)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let payload = object?["payload"] as? [String: Any]

        XCTAssertEqual(object?["type"] as? String, "session.screen.replace")
        XCTAssertEqual(object?["request_id"] as? String, "req_screen_pane_abc_42")
        XCTAssertEqual(payload?["session_id"] as? String, "pane_abc")
        XCTAssertEqual(payload?["seq"] as? Int, 42)
        XCTAssertEqual(payload?["format"] as? String, "plain")
        XCTAssertEqual(payload?["data"] as? String, "red")
        XCTAssertEqual(payload?["cols"] as? Int, 96)
        XCTAssertEqual(payload?["rows"] as? Int, 32)
    }

    func testScreenReplaceCanOmitDimensions() throws {
        let event = RemoteOutboundEvent(
            type: "session.screen.replace",
            requestId: "req_screen_pane_abc_1",
            payload: RemoteSessionScreenReplace(
                sessionId: "pane_abc",
                seq: 1,
                format: .plain,
                data: "screen",
                cols: nil,
                rows: nil
            )
        )

        let data = try JSONEncoder.remoteProtocol.encode(event)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let payload = object?["payload"] as? [String: Any]

        XCTAssertEqual(payload?["format"] as? String, "plain")
        XCTAssertNil(payload?["cols"])
        XCTAssertNil(payload?["rows"])
    }

    func testPhoneInputDecodesTextEnterEscapeAndArrows() throws {
        let textJSON = """
        {"binding_id":"bind_1","session_id":"pane_1","input":{"kind":"text","text":"continue"}}
        """.data(using: .utf8)!
        let enterJSON = """
        {"binding_id":"bind_1","session_id":"pane_1","input":{"kind":"action","action":"enter"}}
        """.data(using: .utf8)!
        let escapeJSON = """
        {"binding_id":"bind_1","session_id":"pane_1","input":{"kind":"action","action":"escape"}}
        """.data(using: .utf8)!
        let stopJSON = """
        {"binding_id":"bind_1","session_id":"pane_1","input":{"kind":"action","action":"stop"}}
        """.data(using: .utf8)!
        let arrowJSON = """
        {"binding_id":"bind_1","session_id":"pane_1","input":{"kind":"action","action":"arrow_up"}}
        """.data(using: .utf8)!

        let text = try JSONDecoder.remoteProtocol.decode(RemotePhoneInputSubmit.self, from: textJSON)
        let enter = try JSONDecoder.remoteProtocol.decode(RemotePhoneInputSubmit.self, from: enterJSON)
        let escape = try JSONDecoder.remoteProtocol.decode(RemotePhoneInputSubmit.self, from: escapeJSON)
        let stop = try JSONDecoder.remoteProtocol.decode(RemotePhoneInputSubmit.self, from: stopJSON)
        let arrow = try JSONDecoder.remoteProtocol.decode(RemotePhoneInputSubmit.self, from: arrowJSON)

        XCTAssertEqual(text.input, .text("continue"))
        XCTAssertEqual(enter.input, .action(.enter))
        XCTAssertEqual(escape.input, .action(.escape))
        XCTAssertEqual(stop.input, .action(.stop))
        XCTAssertEqual(arrow.input, .action(.arrowUp))
    }

    func testSessionKindDecodesUnknownValueAsOther() throws {
        // A kind added server-side after this client shipped must not break
        // decoding — it falls back to .other.
        let unknown = try JSONDecoder.remoteProtocol.decode(
            RemoteSessionKind.self, from: Data("\"gemini-cli\"".utf8))
        XCTAssertEqual(unknown, .other)

        // Known kinds keep their identity, and encoding still emits the
        // raw value (no "other" leakage for known cases).
        let known = try JSONDecoder.remoteProtocol.decode(
            RemoteSessionKind.self, from: Data("\"claude-code\"".utf8))
        XCTAssertEqual(known, .claudeCode)
        let encoded = try JSONEncoder.remoteProtocol.encode(RemoteSessionKind.claudeCode)
        XCTAssertEqual(String(data: encoded, encoding: .utf8), "\"claude-code\"")
    }

    func testServerHelloAndScopedRefreshDecodeAdditively() throws {
        let hello = try JSONDecoder.remoteProtocol.decode(
            RemoteServerHello.self,
            from: Data("""
            {"protocol_version":1,"features":["session_scoped_refresh","vt_snapshot","quota_snapshot","refresh_ack","open_session_kinds","quota_periods_v2"]}
            """.utf8)
        )
        XCTAssertEqual(hello.protocolVersion, 1)
        XCTAssertEqual(Set(hello.features), Set([
            "session_scoped_refresh",
            "vt_snapshot",
            "quota_snapshot",
            "refresh_ack",
            "open_session_kinds",
            "quota_periods_v2",
        ]))

        let scoped = try JSONDecoder.remoteProtocol.decode(
            RemotePhoneRefreshRequest.self,
            from: Data("""
            {"binding_id":"bind_1","session_id":"pane_1","requested_by":"Phone"}
            """.utf8)
        )
        XCTAssertEqual(scoped.sessionId, "pane_1")

        let legacy = try JSONDecoder.remoteProtocol.decode(
            RemotePhoneRefreshRequest.self,
            from: Data("""
            {"binding_id":"bind_1","requested_by":"Phone"}
            """.utf8)
        )
        XCTAssertNil(legacy.sessionId)
    }

    func testQuotaSnapshotNormalizesValuesWithoutLocalPaths() throws {
        let source = QuotaSnapshot(
            claude: ClaudeUsageSnapshot(
                fiveHour: ClaudeUsageWindow(usedPercentage: 24),
                sevenDay: ClaudeUsageWindow(usedPercentage: 61)
            ),
            codex: CodexUsageSnapshot(
                sourceFilePath: "/Users/me/.codex/sessions/private.jsonl",
                capturedAt: Date(timeIntervalSince1970: 100),
                windows: [
                    CodexUsageWindow(
                        key: "primary",
                        label: "5h",
                        usedPercentage: 8,
                        leftPercentage: 92,
                        windowMinutes: 300,
                        resetsAt: nil
                    )
                ]
            ),
            kimi: KimiUsageSnapshot(
                fiveHour: KimiUsageWindow(usedPercentage: 54),
                sevenDay: nil
            ),
            capturedAt: Date(timeIntervalSince1970: 200)
        )

        let remote = RemoteQuotaSnapshot(
            source: source,
            status: .available,
            freshness: QuotaFreshness(codexIsStale: true)
        )
        let data = try JSONEncoder.remoteProtocol.encode(remote)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let providers = try XCTUnwrap(object["providers"] as? [String: Any])
        let codex = try XCTUnwrap(providers["codex"] as? [String: Any])

        XCTAssertFalse(json.contains("source_file_path"))
        XCTAssertFalse(json.contains("/Users/me"))
        XCTAssertEqual(codex["stale"] as? Bool, true)
    }

    func testQuotaSnapshotV2EncodesFourProvidersAndRetainsLegacyWindows() throws {
        let source = quotaSnapshotFixture()
        let grok = GrokBillingSnapshot(
            periods: [
                GrokBillingPeriod(
                    kind: "monthly",
                    usedPercentage: 67,
                    startsAt: Date(timeIntervalSince1970: 300),
                    resetsAt: Date(timeIntervalSince1970: 600)
                ),
                GrokBillingPeriod(
                    kind: "team_pool",
                    usedPercentage: 12,
                    startsAt: nil,
                    resetsAt: nil
                ),
            ],
            observedAt: Date(timeIntervalSince1970: 400),
            isStale: false
        )
        let remote = RemoteQuotaSnapshotV2(
            source: source,
            status: .available,
            freshness: .fresh,
            grokState: .available(grok)
        )

        let data = try JSONEncoder.remoteProtocol.encode(remote)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let providers = try XCTUnwrap(object["providers"] as? [String: Any])
        let claude = try XCTUnwrap(providers["claude"] as? [String: Any])
        let codex = try XCTUnwrap(providers["codex"] as? [String: Any])
        let kimi = try XCTUnwrap(providers["kimi"] as? [String: Any])
        let grokObject = try XCTUnwrap(providers["grok"] as? [String: Any])
        let grokPeriods = try XCTUnwrap(grokObject["periods"] as? [[String: Any]])

        XCTAssertEqual(object["schema_version"] as? Int, 2)
        XCTAssertEqual(Set(providers.keys), Set(["claude", "codex", "kimi", "grok"]))
        XCTAssertNotNil(claude["five_hour"])
        XCTAssertNotNil(claude["seven_day"])
        XCTAssertNotNil(codex["five_hour"])
        XCTAssertNotNil(codex["seven_day"])
        XCTAssertNotNil(kimi["five_hour"])
        XCTAssertNotNil(kimi["seven_day"])
        XCTAssertEqual(grokObject["status"] as? String, "available")
        XCTAssertEqual(grokPeriods.map { $0["kind"] as? String }, ["monthly", "team_pool"])
        XCTAssertEqual(grokPeriods.first?["used_percentage"] as? Double, 67)
        XCTAssertNotNil(grokPeriods.first?["starts_at"])
        XCTAssertNotNil(grokPeriods.first?["resets_at"])
        XCTAssertNil(grokObject["five_hour"])
        XCTAssertNil(grokObject["seven_day"])
    }

    func testQuotaSnapshotV2MapsGrokAbnormalStatesWithoutPeriods() {
        let source = quotaSnapshotFixture()
        let staleSnapshot = GrokBillingSnapshot(
            periods: [
                GrokBillingPeriod(
                    kind: "monthly",
                    usedPercentage: 45,
                    startsAt: nil,
                    resetsAt: nil
                ),
            ],
            observedAt: Date(timeIntervalSince1970: 400),
            isStale: true
        )
        let cases: [(GrokBillingLoadState, RemoteQuotaProviderStatus, Int)] = [
            (.stale(staleSnapshot), .stale, 1),
            (.unauthenticated, .unauthenticated, 0),
            (.unsupported, .unsupported, 0),
            (.unavailable, .unavailable, 0),
        ]

        for (state, expectedStatus, expectedPeriodCount) in cases {
            let remote = RemoteQuotaSnapshotV2(
                source: source,
                status: .available,
                freshness: .fresh,
                grokState: state
            )

            XCTAssertEqual(remote.providers.grok.status, expectedStatus)
            XCTAssertEqual(remote.providers.grok.periods.count, expectedPeriodCount)
        }
    }

    private func quotaSnapshotFixture() -> QuotaSnapshot {
        QuotaSnapshot(
            claude: ClaudeUsageSnapshot(
                fiveHour: ClaudeUsageWindow(usedPercentage: 11),
                sevenDay: ClaudeUsageWindow(usedPercentage: 22)
            ),
            codex: CodexUsageSnapshot(
                sourceFilePath: "/private/codex.jsonl",
                capturedAt: Date(timeIntervalSince1970: 100),
                windows: [
                    CodexUsageWindow(
                        key: "primary",
                        label: "5h",
                        usedPercentage: 33,
                        leftPercentage: 67,
                        windowMinutes: 300,
                        resetsAt: nil
                    ),
                    CodexUsageWindow(
                        key: "secondary",
                        label: "7d",
                        usedPercentage: 44,
                        leftPercentage: 56,
                        windowMinutes: 10_080,
                        resetsAt: nil
                    ),
                ]
            ),
            kimi: KimiUsageSnapshot(
                fiveHour: KimiUsageWindow(usedPercentage: 55),
                sevenDay: KimiUsageWindow(usedPercentage: 66)
            ),
            capturedAt: Date(timeIntervalSince1970: 200)
        )
    }
}
