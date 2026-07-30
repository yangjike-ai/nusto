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

struct KimiTranscriptDelta: Sendable {
    let nextOffset: UInt64
    let remainder: Data
    let events: [KimiWireParser.Event]
    let didReset: Bool
}

actor TranscriptTailReader {
    private static let continuityWitnessSize = 64
    private static let maxReadAttempts = 2

    typealias AfterReadBeforeCommit = @Sendable (
        _ url: URL,
        _ requestedOffset: UInt64,
        _ attempt: Int
    ) throws -> Void

    private enum ReadError: Error {
        case unstableFile
    }

    private struct FileIdentity: Equatable, Sendable {
        let device: UInt64
        let inode: UInt64
        let size: UInt64
    }

    private struct ContinuityState: Sendable {
        let identity: FileIdentity
        let committedOffset: UInt64
        let witness: Data
    }

    private var continuityByURL: [URL: ContinuityState] = [:]
    private var claudeTurnsByURL: [URL: [String: Int]] = [:]
    private let afterReadBeforeCommit: AfterReadBeforeCommit

    init(
        afterReadBeforeCommit: @escaping AfterReadBeforeCommit = { _, _, _ in }
    ) {
        self.afterReadBeforeCommit = afterReadBeforeCommit
    }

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

    /// Kimi's wire.jsonl needs no head/tail bootstrap split: the cwd
    /// mapping lives in the session index (not the file), and replaying
    /// from offset zero is both cheap (wire files are small) and exact —
    /// every event is state-setting, so the final busy/model/usage state
    /// after a full replay is always correct.
    func readKimi(url: URL, offset: UInt64, remainder: Data) throws -> KimiTranscriptDelta {
        let read = try read(url: url, offset: offset, remainder: remainder)
        let split = ClaudeTranscriptDeltaParser.splitCompleteLines(read.data)
        return KimiTranscriptDelta(
            nextOffset: read.nextOffset,
            remainder: split.remainder,
            events: parseKimiLines(split.lines),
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
        var selected = Array(split.lines.prefix(headLines))
            + Array(split.lines.suffix(tailLines))
        // A long-running task can push task_started outside the tail
        // window. Preserve the latest lifecycle edge so bootstrap can
        // distinguish current schemas from legacy token_count-as-idle
        // rollouts and reconstruct the correct busy state.
        if let lifecycle = split.lines.reversed().first(where: isCodexLifecycleLine),
           !selected.contains(lifecycle) {
            selected.append(lifecycle)
        }
        return CodexTranscriptDelta(
            nextOffset: read.nextOffset,
            remainder: split.remainder,
            events: parseCodexLines(selected),
            didReset: read.didReset
        )
    }

    func forget(url: URL) {
        continuityByURL[url] = nil
        claudeTurnsByURL[url] = nil
    }

    private func read(
        url: URL,
        offset: UInt64,
        remainder: Data
    ) throws -> (data: Data, nextOffset: UInt64, didReset: Bool) {
        var requestedOffset = offset
        var requestedRemainder = remainder
        var forceReset = false

        for attempt in 0..<Self.maxReadAttempts {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let identity = try fileIdentity(for: handle)
            let previous = continuityByURL[url]
            let wasReplaced = previous.map {
                $0.identity.device != identity.device || $0.identity.inode != identity.inode
            } ?? false
            let continuityChanged: Bool
            if !forceReset, requestedOffset > 0 {
                continuityChanged = previous.map {
                    $0.committedOffset != requestedOffset
                        || $0.witness.isEmpty
                        || wasReplaced
                        || identity.size < requestedOffset
                        || !continuityMatches(
                            $0.witness,
                            endingAt: requestedOffset,
                            in: handle
                        )
                } ?? true
            } else {
                continuityChanged = false
            }
            let didReset = forceReset
                || wasReplaced
                || identity.size < requestedOffset
                || continuityChanged
            let physicalOffset = didReset ? 0 : requestedOffset
            let carriedRemainder = didReset ? Data() : requestedRemainder
            let trustedPreviousWitness = physicalOffset == 0
                ? Data()
                : previous?.witness ?? Data()

            try handle.seek(toOffset: physicalOffset)
            let fresh = try handle.readToEnd() ?? Data()
            let nextOffset = physicalOffset + UInt64(fresh.count)
            let newWitness = derivedWitness(
                previousWitness: trustedPreviousWitness,
                fresh: fresh
            )
            try afterReadBeforeCommit(url, requestedOffset, attempt)

            let oldBoundaryUnchanged = physicalOffset == 0 || continuityMatches(
                trustedPreviousWitness,
                endingAt: physicalOffset,
                in: handle
            )
            let newBoundaryUnchanged = newWitness.isEmpty || continuityMatches(
                newWitness,
                endingAt: nextOffset,
                in: handle
            )
            guard oldBoundaryUnchanged && newBoundaryUnchanged else {
                guard attempt + 1 < Self.maxReadAttempts else {
                    throw ReadError.unstableFile
                }
                requestedOffset = 0
                requestedRemainder = Data()
                forceReset = true
                continue
            }

            continuityByURL[url] = ContinuityState(
                identity: identity,
                committedOffset: nextOffset,
                witness: newWitness
            )
            return (
                carriedRemainder + fresh,
                nextOffset,
                didReset
            )
        }

        throw ReadError.unstableFile
    }

    private func continuityMatches(
        _ expected: Data,
        endingAt offset: UInt64,
        in handle: FileHandle
    ) -> Bool {
        guard offset >= UInt64(expected.count) else { return false }
        return (try? readExactly(
            count: expected.count,
            at: offset - UInt64(expected.count),
            from: handle
        )) == expected
    }

    private func derivedWitness(previousWitness: Data, fresh: Data) -> Data {
        if fresh.count >= Self.continuityWitnessSize {
            return Data(fresh.suffix(Self.continuityWitnessSize))
        }
        var combined = previousWitness
        combined.append(fresh)
        return Data(combined.suffix(Self.continuityWitnessSize))
    }

    /// `pread` validates continuity against the exact descriptor that was
    /// tailed, without disturbing its current seek position.
    private func readExactly(count: Int, at offset: UInt64, from handle: FileHandle) throws -> Data {
        var data = Data(count: count)
        let bytesRead = data.withUnsafeMutableBytes { buffer -> Int in
            guard let base = buffer.baseAddress else { return 0 }
            return Darwin.pread(handle.fileDescriptor, base, count, off_t(offset))
        }
        guard bytesRead == count else { throw CocoaError(.fileReadUnknown) }
        return data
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

    private func isCodexLifecycleLine(_ line: Data) -> Bool {
        guard let string = String(data: line, encoding: .utf8),
              let event = CodexRolloutParser.parse(line: string)
        else { return false }
        switch event {
        case .taskStarted, .taskComplete, .turnAborted:
            return true
        default:
            return false
        }
    }

    private func parseKimiLines(_ lines: [Data]) -> [KimiWireParser.Event] {
        lines.compactMap { line in
            guard let string = String(data: line, encoding: .utf8) else { return nil }
            return KimiWireParser.parse(line: string)
        }
    }
}
