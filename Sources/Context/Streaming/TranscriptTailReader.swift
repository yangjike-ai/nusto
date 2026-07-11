// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Darwin
import Foundation

struct CodexTranscriptDelta: Sendable {
    let nextOffset: UInt64
    let remainder: Data
    let events: [CodexRolloutParser.Event]
    let didReset: Bool
}

actor TranscriptTailReader {
    private struct FileIdentity: Equatable, Sendable {
        let device: UInt64
        let inode: UInt64
        let size: UInt64
    }

    private var identities: [URL: FileIdentity] = [:]
    private var claudeTurnsByURL: [URL: [String: Int]] = [:]

    func recentJSONLFiles(
        under root: URL,
        filenamePrefix: String?,
        limit: Int
    ) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var candidates: [(url: URL, modified: Date)] = []
        for case let url as URL in enumerator {
            guard url.pathExtension == "jsonl",
                  filenamePrefix.map({ url.lastPathComponent.hasPrefix($0) }) ?? true,
                  let values = try? url.resourceValues(
                    forKeys: [.isRegularFileKey, .contentModificationDateKey]
                  ),
                  values.isRegularFile == true
            else { continue }
            candidates.append((url, values.contentModificationDate ?? .distantPast))
        }
        return candidates
            .sorted { $0.modified > $1.modified }
            .prefix(limit)
            .map(\.url)
    }

    func readClaude(url: URL, offset: UInt64, remainder: Data) throws -> TranscriptDelta {
        let read = try read(url: url, offset: offset, remainder: remainder)
        if read.didReset { claudeTurnsByURL[url] = [:] }
        var turns = claudeTurnsByURL[url] ?? [:]
        let delta = ClaudeTranscriptDeltaParser.parse(
            data: read.data,
            fileURL: url,
            turnByKey: &turns,
            nextOffset: read.nextOffset,
            didReset: read.didReset
        )
        claudeTurnsByURL[url] = turns
        return delta
    }

    func readCodex(url: URL, offset: UInt64, remainder: Data) throws -> CodexTranscriptDelta {
        let read = try read(url: url, offset: offset, remainder: remainder)
        let split = ClaudeTranscriptDeltaParser.splitCompleteLines(read.data)
        return CodexTranscriptDelta(
            nextOffset: read.nextOffset,
            remainder: split.remainder,
            events: parseCodexLines(split.lines),
            didReset: read.didReset
        )
    }

    /// Preserves the existing Codex attach behavior: session metadata comes
    /// from the first eight complete records, while current activity comes
    /// from the last twelve. The read/decode work still stays off MainActor.
    func readCodexBootstrap(
        url: URL,
        headLines: Int = 8,
        tailLines: Int = 12
    ) throws -> CodexTranscriptDelta {
        let read = try read(url: url, offset: 0, remainder: Data())
        let split = ClaudeTranscriptDeltaParser.splitCompleteLines(read.data)
        let selected = Array(split.lines.prefix(headLines))
            + Array(split.lines.suffix(tailLines))
        return CodexTranscriptDelta(
            nextOffset: read.nextOffset,
            remainder: split.remainder,
            events: parseCodexLines(selected),
            didReset: read.didReset
        )
    }

    func forget(url: URL) {
        identities[url] = nil
        claudeTurnsByURL[url] = nil
    }

    private func read(
        url: URL,
        offset: UInt64,
        remainder: Data
    ) throws -> (data: Data, nextOffset: UInt64, didReset: Bool) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let identity = try fileIdentity(for: handle)
        let wasReplaced = identities[url].map {
            $0.device != identity.device || $0.inode != identity.inode
        } ?? false
        let didReset = wasReplaced || identity.size < offset
        let physicalOffset = didReset ? 0 : offset
        let carriedRemainder = didReset ? Data() : remainder

        try handle.seek(toOffset: physicalOffset)
        let fresh = try handle.readToEnd() ?? Data()
        identities[url] = identity
        return (
            carriedRemainder + fresh,
            physicalOffset + UInt64(fresh.count),
            didReset
        )
    }

    /// Identity comes from the exact descriptor we read. Looking up the path
    /// before opening would allow an atomic replace between `stat` and `open`
    /// to associate new bytes with the old inode and replay them next tick.
    private func fileIdentity(for handle: FileHandle) throws -> FileIdentity {
        var info = Darwin.stat()
        guard Darwin.fstat(handle.fileDescriptor, &info) == 0 else {
            throw CocoaError(.fileReadUnknown)
        }
        return FileIdentity(
            device: UInt64(info.st_dev),
            inode: UInt64(info.st_ino),
            size: UInt64(info.st_size)
        )
    }

    private func parseCodexLines(_ lines: [Data]) -> [CodexRolloutParser.Event] {
        lines.compactMap { line in
            guard let string = String(data: line, encoding: .utf8) else { return nil }
            return CodexRolloutParser.parse(line: string)
        }
    }
}
