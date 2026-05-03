import XCTest
@testable import nusto

final class RemoteProtocolTests: XCTestCase {
    func testRegisterRequestEncodesProtocolShape() throws {
        let body = RemoteRegisterRequest(
            inviteToken: "invite",
            deviceLabel: "Quying MacBook Pro",
            publicKey: "nusto-v1-local",
            capabilities: .macDefaults
        )

        let encoded = try JSONEncoder.remoteProtocol.encode(body)
        let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        let capabilities = object?["capabilities"] as? [String: Any]

        XCTAssertEqual(object?["invite_token"] as? String, "invite")
        XCTAssertEqual(object?["device_label"] as? String, "Quying MacBook Pro")
        XCTAssertEqual(object?["public_key"] as? String, "nusto-v1-local")
        XCTAssertEqual(capabilities?["terminal_sessions"] as? Bool, true)
        XCTAssertEqual(capabilities?["release_check"] as? Bool, true)
        XCTAssertEqual(capabilities?["input_actions"] as? [String], ["text", "enter", "escape"])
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
                    capabilities: [.text, .enter, .escape]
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

    func testPhoneInputDecodesTextAndEscape() throws {
        let textJSON = """
        {"binding_id":"bind_1","session_id":"pane_1","input":{"kind":"text","text":"continue"}}
        """.data(using: .utf8)!
        let escapeJSON = """
        {"binding_id":"bind_1","session_id":"pane_1","input":{"kind":"action","action":"escape"}}
        """.data(using: .utf8)!

        let text = try JSONDecoder.remoteProtocol.decode(RemotePhoneInputSubmit.self, from: textJSON)
        let escape = try JSONDecoder.remoteProtocol.decode(RemotePhoneInputSubmit.self, from: escapeJSON)

        XCTAssertEqual(text.input, .text("continue"))
        XCTAssertEqual(escape.input, .action(.escape))
    }
}
