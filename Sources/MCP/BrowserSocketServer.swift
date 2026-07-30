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

/// Listens on a per-pid Unix socket and dispatches length-prefixed JSON-RPC
/// frames to a caller-supplied handler. BSD sockets directly because
/// `NWListener` only supports `NWEndpoint.unix` on macOS 14+, and our
/// deployment target is 13.0.
///
/// Lifecycle: `start()` opens the listener fd, spawns one accept loop on a
/// background `DispatchQueue`. Each accepted connection is serviced by a
/// detached `Task` that owns its fd. `stop()` closes the listener fd
/// (which releases the accept loop) and removes the pid directory.
@MainActor
final class BrowserSocketServer {
    let socketURL: URL
    // Read by the background accept loop's isAlive check and by stop()
    // / deinit on the main actor. Int32 reads/writes are single-word
    // atomic on arm64 + x86_64, so the data race the strict-concurrency
    // checker worries about can't manifest in practice. `nonisolated(unsafe)`
    // surfaces this assertion explicitly so future readers know to keep
    // mutations limited to atomic-sized stores.
    nonisolated(unsafe) private var listenFd: Int32 = -1
    private let acceptQueue = DispatchQueue(label: "nusto.mcp.accept")

    /// Closure invoked for every received request frame. Returning an
    /// empty `Data()` produces a zero-length response frame; the caller
    /// is responsible for encoding a valid JSON-RPC response inside.
    var handler: @Sendable (Data) async -> Data = { _ in Data() }

    /// Per-pid working directory for socket + sidecar files. Shared by
    /// the server (`socketURL`), the env-injection path (sidecar
    /// `session-<paneid>` files), and the `nusto-mcp` binary that reads
    /// both. Computed nonisolated so init / static helpers can use it.
    nonisolated static func runtimeDirectory() -> URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/nusto/\(getpid())", isDirectory: true)
    }

    /// Canonical socket path inside `runtimeDirectory()`. Matches what
    /// the env injects into shells via `NUSTO_BROWSER_SOCKET`.
    nonisolated static func defaultSocketURL() -> URL {
        runtimeDirectory().appendingPathComponent("browser.sock")
    }

    init() {
        self.socketURL = Self.defaultSocketURL()
    }

    /// Bind, listen, and start accepting. Throws if the socket can't be
    /// created or bound; callers can decide whether to retry or fail
    /// loud.
    func start() throws {
        let dir = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // Stale socket from a previous run with the same pid (rare, but
        // possible after a crash) — unlink before bind.
        try? FileManager.default.removeItem(at: socketURL)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = socketURL.path
        let pathCapacity = MemoryLayout.size(ofValue: addr.sun_path)
        precondition(path.utf8.count < pathCapacity, "socket path too long")
        _ = withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: pathCapacity) { cstr in
                path.withCString { strncpy(cstr, $0, pathCapacity - 1) }
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { addrPtr in
            addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EADDRINUSE)
        }
        guard Darwin.listen(fd, 4) == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EIO)
        }

        listenFd = fd
        let captureHandler = handler
        acceptQueue.async { [weak self] in
            Self.acceptLoop(fd: fd, handler: captureHandler) { [weak self] in
                guard let self else { return false }
                return self.listenFd >= 0
            }
        }
    }

    /// Background accept loop. Runs until `isAlive()` returns false (i.e.
    /// until `stop()` clears the listen fd). Each accepted client is
    /// handed off to a detached Task to do its own length-prefixed frame
    /// loop.
    nonisolated private static func acceptLoop(
        fd: Int32,
        handler: @escaping @Sendable (Data) async -> Data,
        isAlive: @escaping @Sendable () -> Bool
    ) {
        while isAlive() {
            let client = accept(fd, nil, nil)
            if client < 0 {
                // accept can return EINTR; continue if the listener is
                // still alive, otherwise break out.
                if !isAlive() { return }
                continue
            }
            Task.detached { [handler] in
                await Self.serve(fd: client, handler: handler)
            }
        }
    }

    /// Per-connection read/write loop. Reads bytes into a rolling buffer
    /// and decodes as many complete frames as it contains, calling
    /// `handler` for each one and writing back a length-prefixed
    /// response. Exits on EOF or read error and closes the fd.
    nonisolated private static func serve(fd: Int32, handler: @Sendable (Data) async -> Data) async {
        defer { Darwin.close(fd) }
        var buffer = Data()
        let chunkSize = 4096
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        while !Task.isCancelled {
            let n = chunk.withUnsafeMutableBufferPointer { ptr -> Int in
                Darwin.read(fd, ptr.baseAddress, ptr.count)
            }
            if n <= 0 { return }
            buffer.append(chunk, count: n)

            while buffer.count >= 4 {
                let lengthBE: UInt32 = buffer.prefix(4).withUnsafeBytes { raw in
                    raw.loadUnaligned(as: UInt32.self)
                }
                let length = Int(UInt32(bigEndian: lengthBE))
                let total = 4 + length
                guard buffer.count >= total else { break }
                let body = Data(buffer[buffer.startIndex.advanced(by: 4)..<buffer.startIndex.advanced(by: total)])
                buffer.removeSubrange(buffer.startIndex..<buffer.startIndex.advanced(by: total))

                let response = await handler(body)
                var lengthOut = UInt32(response.count).bigEndian
                var frame = Data(capacity: response.count + 4)
                withUnsafeBytes(of: &lengthOut) { frame.append(contentsOf: $0) }
                frame.append(response)
                _ = frame.withUnsafeBytes { ptr -> Int in
                    Darwin.write(fd, ptr.baseAddress, ptr.count)
                }
            }
        }
    }

    /// Close the listen fd (terminating the accept loop) and remove the
    /// pid directory. Idempotent.
    func stop() {
        if listenFd >= 0 {
            let fd = listenFd
            listenFd = -1
            Darwin.close(fd)
        }
        try? FileManager.default.removeItem(at: socketURL.deletingLastPathComponent())
    }

    deinit {
        if listenFd >= 0 {
            Darwin.close(listenFd)
        }
    }
}
