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

import Foundation

/// Minimal Codable wrapper for arbitrary JSON values. Used wherever the
/// JSON-RPC protocol surface admits "any value" — `params`, `result`,
/// `error.data`. We don't try to be a general-purpose AnyCodable; only
/// the value types JSON-RPC actually transports are supported.
struct AnyCodable: Codable, @unchecked Sendable {
    let value: Any

    init(_ value: Any?) {
        self.value = value ?? NSNull()
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self.value = NSNull()
        } else if let b = try? c.decode(Bool.self) {
            self.value = b
        } else if let i = try? c.decode(Int.self) {
            self.value = i
        } else if let d = try? c.decode(Double.self) {
            self.value = d
        } else if let s = try? c.decode(String.self) {
            self.value = s
        } else if let a = try? c.decode([AnyCodable].self) {
            self.value = a.map { $0.value }
        } else if let o = try? c.decode([String: AnyCodable].self) {
            self.value = o.mapValues { $0.value }
        } else {
            throw DecodingError.dataCorruptedError(
                in: c, debugDescription: "AnyCodable: unsupported JSON value"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch value {
        case is NSNull:
            try c.encodeNil()
        case let b as Bool:
            try c.encode(b)
        case let i as Int:
            try c.encode(i)
        case let d as Double:
            try c.encode(d)
        case let s as String:
            try c.encode(s)
        case let a as [Any]:
            try c.encode(a.map { AnyCodable($0) })
        case let o as [String: Any]:
            try c.encode(o.mapValues { AnyCodable($0) })
        default:
            throw EncodingError.invalidValue(
                value, .init(codingPath: encoder.codingPath,
                             debugDescription: "AnyCodable: unsupported value of type \(type(of: value))")
            )
        }
    }
}

struct JSONRPCRequest: Codable {
    let jsonrpc: String
    let id: Int?
    let method: String
    let params: [String: AnyCodable]?

    init(id: Int?, method: String, params: [String: AnyCodable]? = nil) {
        self.jsonrpc = "2.0"
        self.id = id
        self.method = method
        self.params = params
    }
}

struct JSONRPCResponse: Codable {
    let jsonrpc: String
    let id: Int?
    let result: AnyCodable?
    let error: JSONRPCError?

    init(id: Int?, result: AnyCodable? = nil, error: JSONRPCError? = nil) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = result
        self.error = error
    }
}

struct JSONRPCError: Codable, Error {
    let code: Int
    let message: String
    let data: AnyCodable?

    init(code: Int, message: String, data: AnyCodable? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }
}

/// 4-byte big-endian length prefix + JSON body. Symmetric for requests and
/// responses; `decodeRequest` / `decodeResponse` only differ in the
/// Decodable type they pin.
enum JSONRPCFramer {
    /// Frame an encodable value. Unconditional — caller is responsible for
    /// passing a value that JSONEncoder accepts.
    static func encode(_ value: some Encodable) throws -> Data {
        let body = try JSONEncoder().encode(value)
        var lengthBE = UInt32(body.count).bigEndian
        var out = Data(capacity: body.count + 4)
        withUnsafeBytes(of: &lengthBE) { out.append(contentsOf: $0) }
        out.append(body)
        return out
    }

    /// Try to decode one frame from the start of `buffer`. Returns
    /// `nil` if the buffer is short of either the length prefix or the
    /// body. Returns `(value, bytesConsumed)` on success — caller drops
    /// the consumed prefix and continues.
    static func decodeRequest(from buffer: Data) throws -> (JSONRPCRequest, Int)? {
        try decode(JSONRPCRequest.self, from: buffer)
    }

    static func decodeResponse(from buffer: Data) throws -> (JSONRPCResponse, Int)? {
        try decode(JSONRPCResponse.self, from: buffer)
    }

    private static func decode<T: Decodable>(_: T.Type, from buffer: Data) throws -> (T, Int)? {
        guard buffer.count >= 4 else { return nil }
        let prefix = buffer.prefix(4)
        let lengthBE: UInt32 = prefix.withUnsafeBytes { raw in
            raw.loadUnaligned(as: UInt32.self)
        }
        let length = Int(UInt32(bigEndian: lengthBE))
        let total = 4 + length
        guard buffer.count >= total else { return nil }
        let body = buffer[buffer.startIndex.advanced(by: 4)..<buffer.startIndex.advanced(by: total)]
        let value = try JSONDecoder().decode(T.self, from: Data(body))
        return (value, total)
    }
}
