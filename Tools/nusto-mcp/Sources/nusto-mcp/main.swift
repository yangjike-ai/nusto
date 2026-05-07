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

import Darwin
import Foundation

// MARK: - Logging

/// Stderr is the only legal log channel — stdout carries MCP frames.
func logStderr(_ message: String) {
    FileHandle.standardError.write((message + "\n").data(using: .utf8) ?? Data())
}

// MARK: - Env

/// Required: path to nusto's per-pid Unix socket. Without it we can't bridge.
guard let socketPath = ProcessInfo.processInfo.environment["NUSTO_BROWSER_SOCKET"],
      !socketPath.isEmpty
else {
    logStderr("nusto-mcp: NUSTO_BROWSER_SOCKET not set")
    exit(1)
}

/// Optional: agent session id (terminal pane UUID once an AI shell is detected).
/// Threaded into every tool/call so the dispatcher can resolve the bonded browser.
let agentSessionId = ProcessInfo.processInfo.environment["NUSTO_AGENT_SESSION_ID"]

/// Optional: terminal pane UUID. Used as a fallback when the AI session id
/// hasn't been established yet (the dispatcher accepts either).
let terminalId = ProcessInfo.processInfo.environment["NUSTO_TERMINAL_ID"]

// MARK: - Unix socket bridge

/// Connects to nusto's Unix socket and exchanges length-prefixed JSON-RPC
/// frames. The bridge is single-threaded and synchronous: every MCP
/// `tools/call` blocks until the verb returns. That's fine for v1 because
/// the parent CLI only issues one tool call at a time.
final class UnixSocketBridge {
    private var fd: Int32 = -1
    private let path: String

    init(path: String) {
        self.path = path
    }

    /// Open and connect a fresh `AF_UNIX` stream socket. Idempotent: if
    /// already connected, returns true without re-dialling.
    func connect() -> Bool {
        if fd >= 0 { return true }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else {
            logStderr("nusto-mcp: socket() failed: \(String(cString: strerror(errno)))")
            return false
        }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let cap = MemoryLayout.size(ofValue: addr.sun_path)
        if path.utf8.count >= cap {
            logStderr("nusto-mcp: socket path too long: \(path)")
            Darwin.close(s)
            return false
        }
        _ = withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: cap) { cstr in
                path.withCString { strncpy(cstr, $0, cap - 1) }
            }
        }
        let rc = withUnsafePointer(to: &addr) { addrPtr -> Int32 in
            addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(s, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else {
            logStderr("nusto-mcp: connect(\(path)) failed: \(String(cString: strerror(errno)))")
            Darwin.close(s)
            return false
        }
        fd = s
        return true
    }

    /// Send one length-prefixed JSON-RPC request and read back exactly one
    /// length-prefixed JSON-RPC response. Returns the decoded response
    /// dictionary or nil on any I/O / decode failure.
    func roundTrip(_ requestObject: [String: Any]) -> [String: Any]? {
        guard connect() else { return nil }
        do {
            let body = try JSONSerialization.data(withJSONObject: requestObject, options: [])
            var lengthBE = UInt32(body.count).bigEndian
            var frame = Data(capacity: body.count + 4)
            withUnsafeBytes(of: &lengthBE) { frame.append(contentsOf: $0) }
            frame.append(body)
            guard writeAll(frame) else { return nil }
        } catch {
            logStderr("nusto-mcp: encode request failed: \(error)")
            return nil
        }

        // Read 4-byte big-endian length prefix.
        guard let prefix = readExact(4) else { return nil }
        let lengthBE: UInt32 = prefix.withUnsafeBytes { raw in
            raw.loadUnaligned(as: UInt32.self)
        }
        let length = Int(UInt32(bigEndian: lengthBE))
        guard length >= 0, length < 64 * 1024 * 1024 else {
            logStderr("nusto-mcp: implausible response length: \(length)")
            return nil
        }
        guard let body = readExact(length) else { return nil }
        guard let obj = try? JSONSerialization.jsonObject(with: body, options: []) as? [String: Any] else {
            logStderr("nusto-mcp: response was not a JSON object")
            return nil
        }
        return obj
    }

    /// Loop `write(2)` until the buffer is fully drained or we see an error.
    private func writeAll(_ data: Data) -> Bool {
        var sent = 0
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            while sent < data.count {
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if n < 0 {
                    if errno == EINTR { continue }
                    logStderr("nusto-mcp: write failed: \(String(cString: strerror(errno)))")
                    return false
                }
                if n == 0 { return false }
                sent += n
            }
            return true
        }
    }

    /// Loop `read(2)` until exactly `count` bytes are accumulated. Returns
    /// nil on EOF / error so callers can surface a clean MCP error.
    private func readExact(_ count: Int) -> Data? {
        var buffer = Data(count: count)
        var got = 0
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            while got < count {
                let n = Darwin.read(fd, base.advanced(by: got), count - got)
                if n < 0 {
                    if errno == EINTR { continue }
                    logStderr("nusto-mcp: read failed: \(String(cString: strerror(errno)))")
                    return false
                }
                if n == 0 { return false }
                got += n
            }
            return true
        }
        return ok ? buffer : nil
    }

    deinit {
        if fd >= 0 { Darwin.close(fd) }
    }
}

// MARK: - MCP tool descriptors

/// Build all 13 browser tool descriptors. Names, descriptions and
/// `inputSchema` shapes mirror the verb surface in the spec; an MCP client
/// uses these to advertise the tools to the model. `browser_id` is always
/// optional — the dispatcher resolves the caller's bonded browser when
/// missing.
func buildToolDescriptors() -> [[String: Any]] {
    func tool(name: String, description: String, properties: [String: [String: Any]],
              required: [String]) -> [String: Any] {
        return [
            "name": name,
            "description": description,
            "inputSchema": [
                "type": "object",
                "properties": properties,
                "required": required
            ]
        ]
    }
    let browserIdProp: [String: Any] = [
        "type": "string",
        "description": "Optional: explicit browser pane id (UUID) to target instead of the auto-resolved bonded one"
    ]
    return [
        tool(
            name: "browser_navigate",
            description: "Navigate the agent's bonded browser to a URL. Auto-spawns a new browser pane next to the agent's terminal if no bonded browser exists yet.",
            properties: [
                "url": ["type": "string", "description": "Absolute URL to navigate to"],
                "browser_id": browserIdProp
            ],
            required: ["url"]
        ),
        tool(
            name: "browser_back",
            description: "Go back one entry in the bonded browser's history.",
            properties: ["browser_id": browserIdProp],
            required: []
        ),
        tool(
            name: "browser_forward",
            description: "Go forward one entry in the bonded browser's history.",
            properties: ["browser_id": browserIdProp],
            required: []
        ),
        tool(
            name: "browser_reload",
            description: "Reload the current page in the bonded browser.",
            properties: ["browser_id": browserIdProp],
            required: []
        ),
        tool(
            name: "browser_url",
            description: "Return the current URL of the bonded browser.",
            properties: ["browser_id": browserIdProp],
            required: []
        ),
        tool(
            name: "browser_title",
            description: "Return the document title of the page in the bonded browser.",
            properties: ["browser_id": browserIdProp],
            required: []
        ),
        tool(
            name: "browser_snapshot",
            description: "Capture an accessibility-tree snapshot of the bonded browser. Returns a nested {ref, role, name, value, children} structure; refs are stable for the lifetime of a navigation and can be passed back to browser_click / browser_fill.",
            properties: ["browser_id": browserIdProp],
            required: []
        ),
        tool(
            name: "browser_click",
            description: "Click the element identified by `ref` (from a prior browser_snapshot).",
            properties: [
                "ref": ["type": "string", "description": "Element ref returned by browser_snapshot"],
                "browser_id": browserIdProp
            ],
            required: ["ref"]
        ),
        tool(
            name: "browser_fill",
            description: "Type `text` into the input/textarea identified by `ref` (from a prior browser_snapshot). Fires `input` and `change` events so React-style controlled components observe the update.",
            properties: [
                "ref": ["type": "string", "description": "Element ref returned by browser_snapshot"],
                "text": ["type": "string", "description": "Text to set as the value"],
                "browser_id": browserIdProp
            ],
            required: ["ref", "text"]
        ),
        tool(
            name: "browser_evaluate",
            description: "Run arbitrary JavaScript in the bonded browser via WKWebView.evaluateJavaScript. Returns the JSON-serializable result.",
            properties: [
                "js": ["type": "string", "description": "JavaScript expression / IIFE to evaluate"],
                "browser_id": browserIdProp
            ],
            required: ["js"]
        ),
        tool(
            name: "browser_screenshot",
            description: "Take a screenshot of the bonded browser. Returns base64-encoded PNG (default) or JPEG bytes.",
            properties: [
                "format": ["type": "string", "description": "Image format: 'png' (default) or 'jpeg'"],
                "browser_id": browserIdProp
            ],
            required: []
        ),
        tool(
            name: "browser_console_logs",
            description: "Drain console log entries captured by the bonded browser since the given timestamp. When `since` is omitted, returns the full bounded buffer (last ~1000 entries).",
            properties: [
                "since": ["type": "number", "description": "Unix epoch milliseconds; only entries with ts > since are returned"],
                "browser_id": browserIdProp
            ],
            required: []
        ),
        tool(
            name: "browser_list",
            description: "List every browser pane in the caller's workspace: id, url, title, owner, paired_terminal_id, focused.",
            properties: [:],
            required: []
        )
    ]
}

let toolDescriptors = buildToolDescriptors()
let toolNames = Set(toolDescriptors.compactMap { $0["name"] as? String })

// MARK: - JSON helpers

/// Encode `obj` as a single line of JSON on stdout and flush immediately.
/// Stdio MCP uses LF-delimited JSON-RPC; one object per line, no length
/// prefix. We rely on JSONSerialization producing compact output, then
/// strip any embedded newlines defensively.
func writeJSONLine(_ obj: [String: Any]) {
    do {
        let data = try JSONSerialization.data(withJSONObject: obj, options: [])
        guard var str = String(data: data, encoding: .utf8) else { return }
        // JSONSerialization shouldn't emit \n in compact mode, but normalize
        // just in case any string value contains a literal newline that
        // slipped through in some future edit.
        if str.contains("\n") { str = str.replacingOccurrences(of: "\n", with: " ") }
        FileHandle.standardOutput.write(Data((str + "\n").utf8))
    } catch {
        logStderr("nusto-mcp: encode response failed: \(error)")
    }
}

/// Build a JSON-RPC error envelope shaped for MCP responses. `id` matches
/// the request; pass `NSNull` for parse errors with no recoverable id.
func makeErrorResponse(id: Any, code: Int, message: String) -> [String: Any] {
    return [
        "jsonrpc": "2.0",
        "id": id,
        "error": [
            "code": code,
            "message": message
        ]
    ]
}

/// Build a JSON-RPC result envelope.
func makeResultResponse(id: Any, result: Any) -> [String: Any] {
    return [
        "jsonrpc": "2.0",
        "id": id,
        "result": result
    ]
}

// MARK: - MCP request handling

/// Dispatch a single decoded MCP request. Returns nil for notifications
/// (which must not produce a response on the wire) and a response object
/// for everything else.
func handle(request: [String: Any], bridge: UnixSocketBridge) -> [String: Any]? {
    let method = (request["method"] as? String) ?? ""
    let id = request["id"] ?? NSNull()

    switch method {
    case "initialize":
        let result: [String: Any] = [
            "protocolVersion": "2024-11-05",
            "capabilities": [
                "tools": ["listChanged": false]
            ],
            "serverInfo": [
                "name": "nusto-mcp",
                "version": "0.1.0"
            ]
        ]
        return makeResultResponse(id: id, result: result)

    case "notifications/initialized", "notifications/cancelled":
        // Notifications carry no id and expect no response.
        return nil

    case "tools/list":
        return makeResultResponse(id: id, result: ["tools": toolDescriptors])

    case "tools/call":
        return handleToolsCall(request: request, id: id, bridge: bridge)

    case "shutdown":
        return makeResultResponse(id: id, result: NSNull())

    case "ping":
        // Optional MCP ping; respond with empty result.
        return makeResultResponse(id: id, result: [:] as [String: Any])

    default:
        return makeErrorResponse(id: id, code: -32601, message: "Method not found: \(method)")
    }
}

/// Translate `tools/call` → JSON-RPC over the Unix socket → MCP tool result.
/// MCP tool results are wrapped as `{ content: [{ type: "text", text: ... }] }`;
/// errors from the dispatcher are surfaced both as JSON-RPC errors and as
/// `isError: true` content for clients that prefer to read text.
func handleToolsCall(request: [String: Any], id: Any, bridge: UnixSocketBridge) -> [String: Any] {
    guard let params = request["params"] as? [String: Any],
          let toolName = params["name"] as? String
    else {
        return makeErrorResponse(id: id, code: -32602, message: "tools/call: missing name")
    }
    guard toolNames.contains(toolName) else {
        return makeErrorResponse(id: id, code: -32601, message: "Unknown tool: \(toolName)")
    }
    var arguments = (params["arguments"] as? [String: Any]) ?? [:]
    if let sid = agentSessionId, !sid.isEmpty {
        arguments["_session_id"] = sid
    }
    if let tid = terminalId, !tid.isEmpty {
        arguments["_terminal_id"] = tid
    }
    let nustoRequest: [String: Any] = [
        "jsonrpc": "2.0",
        "id": (id as? Int) ?? 0,
        "method": toolName,
        "params": arguments
    ]
    guard let response = bridge.roundTrip(nustoRequest) else {
        return makeErrorResponse(id: id, code: -32603,
                                 message: "nusto-mcp: failed to talk to nusto over \(socketPath)")
    }
    if let errObj = response["error"] as? [String: Any] {
        let code = (errObj["code"] as? Int) ?? -32603
        let message = (errObj["message"] as? String) ?? "unknown error"
        // Surface as both a JSON-RPC error AND as isError content; some
        // MCP clients route on one, some on the other.
        return [
            "jsonrpc": "2.0",
            "id": id,
            "result": [
                "isError": true,
                "content": [[
                    "type": "text",
                    "text": "Error \(code): \(message)"
                ]]
            ]
        ]
    }
    let result = response["result"] ?? NSNull()
    let text: String
    if let data = try? JSONSerialization.data(withJSONObject: result, options: [.fragmentsAllowed, .sortedKeys]),
       let s = String(data: data, encoding: .utf8) {
        text = s
    } else {
        text = String(describing: result)
    }
    return makeResultResponse(id: id, result: [
        "content": [[
            "type": "text",
            "text": text
        ]]
    ])
}

// MARK: - Run loop

let bridge = UnixSocketBridge(path: socketPath)

/// Read line-delimited JSON-RPC from stdin, dispatch, write each response
/// as one JSON line on stdout. We don't reconnect the Unix socket between
/// calls — the bridge holds the fd open for the lifetime of the process.
while let line = readLine(strippingNewline: true) {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { continue }
    guard let data = trimmed.data(using: .utf8),
          let request = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
    else {
        // Per JSON-RPC, parse errors return id = null.
        writeJSONLine(makeErrorResponse(id: NSNull(), code: -32700, message: "Parse error"))
        continue
    }
    if let response = handle(request: request, bridge: bridge) {
        writeJSONLine(response)
    }
}
