// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import XCTest
@testable import Nusto

final class JSONRPCTests: XCTestCase {
    func testRequestRoundTrip() throws {
        let req = JSONRPCRequest(
            id: 1, method: "browser_navigate",
            params: ["url": AnyCodable("https://example.com")]
        )
        let frame = try JSONRPCFramer.encode(req)
        let decoded = try JSONRPCFramer.decodeRequest(from: frame)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.0.method, "browser_navigate")
        XCTAssertEqual(decoded?.0.id, 1)
        XCTAssertEqual(decoded?.0.jsonrpc, "2.0")
        XCTAssertEqual(decoded?.0.params?["url"]?.value as? String, "https://example.com")
        XCTAssertEqual(decoded?.1, frame.count)
    }

    func testResponseRoundTrip() throws {
        let resp = JSONRPCResponse(
            id: 7, result: AnyCodable(["title": "Example"])
        )
        let frame = try JSONRPCFramer.encode(resp)
        let decoded = try JSONRPCFramer.decodeResponse(from: frame)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.0.id, 7)
        XCTAssertNil(decoded?.0.error)
        let result = decoded?.0.result?.value as? [String: Any]
        XCTAssertEqual(result?["title"] as? String, "Example")
    }

    func testErrorResponseRoundTrip() throws {
        let resp = JSONRPCResponse(
            id: 9, result: nil,
            error: JSONRPCError(code: -32601, message: "Method not found: foo")
        )
        let frame = try JSONRPCFramer.encode(resp)
        let decoded = try JSONRPCFramer.decodeResponse(from: frame)
        XCTAssertEqual(decoded?.0.error?.code, -32601)
        XCTAssertEqual(decoded?.0.error?.message, "Method not found: foo")
    }

    func testFramePrefixIsBigEndianLength() throws {
        let req = JSONRPCRequest(id: 1, method: "browser_list", params: nil)
        let frame = try JSONRPCFramer.encode(req)
        XCTAssertGreaterThanOrEqual(frame.count, 4)
        let prefix = frame.prefix(4)
        let length: UInt32 = prefix.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        XCTAssertEqual(Int(UInt32(bigEndian: length)), frame.count - 4)
    }

    func testIncompletePrefixReturnsNil() throws {
        let result = try JSONRPCFramer.decodeRequest(from: Data([0x00, 0x00, 0x00]))
        XCTAssertNil(result)
    }

    func testIncompleteBodyReturnsNil() throws {
        // Length prefix says 100 bytes follow, but we only supply 5.
        var bytes = Data([0x00, 0x00, 0x00, 0x64])
        bytes.append(contentsOf: [0x7B, 0x22, 0x69, 0x64, 0x22])
        let result = try JSONRPCFramer.decodeRequest(from: bytes)
        XCTAssertNil(result)
    }

    func testTwoFramesBackToBack() throws {
        let a = try JSONRPCFramer.encode(
            JSONRPCRequest(id: 1, method: "browser_list", params: nil)
        )
        let b = try JSONRPCFramer.encode(
            JSONRPCRequest(id: 2, method: "browser_url", params: nil)
        )
        let buffer = a + b

        let first = try JSONRPCFramer.decodeRequest(from: buffer)
        XCTAssertEqual(first?.0.id, 1)
        XCTAssertEqual(first?.1, a.count)

        let rest = buffer.dropFirst(first?.1 ?? 0)
        let second = try JSONRPCFramer.decodeRequest(from: Data(rest))
        XCTAssertEqual(second?.0.id, 2)
    }

    func testNotificationHasNullId() throws {
        let req = JSONRPCRequest(id: nil, method: "browser_reload", params: nil)
        let frame = try JSONRPCFramer.encode(req)
        let decoded = try JSONRPCFramer.decodeRequest(from: frame)
        XCTAssertNil(decoded?.0.id)
        XCTAssertEqual(decoded?.0.method, "browser_reload")
    }

    func testAnyCodableRoundTripsNestedValues() throws {
        let payload = AnyCodable([
            "n": 3,
            "active": true,
            "tags": ["a", "b"]
        ] as [String: Any])
        let data = try JSONEncoder().encode(payload)
        let back = try JSONDecoder().decode(AnyCodable.self, from: data)
        let dict = back.value as? [String: Any]
        XCTAssertEqual(dict?["n"] as? Int, 3)
        XCTAssertEqual(dict?["active"] as? Bool, true)
        XCTAssertEqual(dict?["tags"] as? [String], ["a", "b"])
    }
}
