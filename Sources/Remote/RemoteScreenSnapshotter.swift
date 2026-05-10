import Foundation

enum RemoteScreenPublishMode: Equatable, Hashable {
    case plainAppend
    case plainScreenReplace
}

enum RemoteScreenSnapshot: Equatable {
    case plainAppend(RemoteSessionOutputAppend)
    case screenReplace(RemoteSessionScreenReplace)
}

@MainActor
final class RemoteScreenSnapshotter {
    static let plainAppendTextLimit = 65_536
    static let screenReplaceDataLimit = 524_288
    static let screenReplaceMaxLines = 500

    private struct StateKey: Hashable {
        let sessionId: String
        let mode: RemoteScreenPublishMode
    }

    private var lastTextByKey: [StateKey: String] = [:]
    private var seqByKey: [StateKey: Int] = [:]

    func makeSnapshot(
        sessionId: String,
        handle: RemoteTerminalHandle,
        mode: RemoteScreenPublishMode = .plainAppend,
        force: Bool = false
    ) -> RemoteScreenSnapshot? {
        switch mode {
        case .plainAppend:
            return makePlainAppendSnapshot(sessionId: sessionId, handle: handle, mode: mode, force: force)
        case .plainScreenReplace:
            return makePlainScreenReplaceSnapshot(sessionId: sessionId, handle: handle, mode: mode, force: force)
        }
    }

    private func makePlainAppendSnapshot(
        sessionId: String,
        handle: RemoteTerminalHandle,
        mode: RemoteScreenPublishMode,
        force: Bool
    ) -> RemoteScreenSnapshot? {
        let text = handle.visibleText()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard text.count <= Self.plainAppendTextLimit else { return nil }
        let key = StateKey(sessionId: sessionId, mode: mode)
        if !force {
            guard lastTextByKey[key] != text else { return nil }
        }

        lastTextByKey[key] = text
        let nextSeq = nextSequence(for: key)

        return .plainAppend(RemoteSessionOutputAppend(
            sessionId: sessionId,
            seq: nextSeq,
            stream: "system",
            text: text,
            style: "plain"
        ))
    }

    private func makePlainScreenReplaceSnapshot(
        sessionId: String,
        handle: RemoteTerminalHandle,
        mode: RemoteScreenPublishMode,
        force: Bool
    ) -> RemoteScreenSnapshot? {
        let raw = handle.screenText(Self.screenReplaceMaxLines)
        guard !raw.isEmpty else { return nil }
        let text = Self.normalizeScrollback(raw)
        guard !text.isEmpty else { return nil }
        guard text.count <= Self.screenReplaceDataLimit else { return nil }
        let key = StateKey(sessionId: sessionId, mode: mode)
        if !force {
            guard lastTextByKey[key] != text else { return nil }
        }

        lastTextByKey[key] = text
        let nextSeq = nextSequence(for: key)

        let grid = handle.gridSize()
        return .screenReplace(RemoteSessionScreenReplace(
            sessionId: sessionId,
            seq: nextSeq,
            format: .plain,
            data: text,
            cols: grid?.cols,
            rows: grid?.rows
        ))
    }

    /// Strip artefacts that pile up in ghostty's scrollback when a TUI
    /// over-draws (spinner / status bar redraws, resize-driven re-flows that
    /// leave an old-width copy of the same block alongside the new-width one).
    ///
    /// Two heuristics, applied in order:
    /// 1. Collapse runs of >=3 consecutive blank lines into a single blank
    ///    line. The 47/54-line empty bands observed in production are spinner
    ///    overdraw; they carry no information on the phone.
    /// 2. Dedupe immediately-repeated non-blank line blocks. After (1) we walk
    ///    the lines and, whenever a block of N consecutive non-blank lines is
    ///    followed (after at most one blank line) by an exact-match block of
    ///    >= N lines, drop the earlier copy. This eliminates the "old-wrap +
    ///    new-wrap of the same content" double-print observed after a pane
    ///    resize, where one of the two wrap layouts ends up textually equal
    ///    to the other once trailing-space padding is stripped.
    static func normalizeScrollback(_ text: String) -> String {
        let rawLines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        // Strip trailing whitespace on each line — old-wrap copies often have
        // padding to the previous column count that masks otherwise-identical
        // content.
        let trimmed = rawLines.map { line in
            String(line.reversed().drop(while: { $0 == " " || $0 == "\t" }).reversed())
        }
        // (1) collapse blank-line runs.
        var collapsed: [String] = []
        var blankRun = 0
        for line in trimmed {
            if line.isEmpty {
                blankRun += 1
                if blankRun <= 1 { collapsed.append(line) }
            } else {
                blankRun = 0
                collapsed.append(line)
            }
        }
        // (2) dedupe back-to-back identical blocks (size 2..=12, the typical
        // status-bar / progress-block size). For each candidate block size k
        // starting from largest, if collapsed[i..<i+k] == collapsed[i+k..<i+2k]
        // (allowing one optional blank gap), drop the earlier copy.
        var i = 0
        var deduped: [String] = []
        while i < collapsed.count {
            var consumed = 1
            blockScan: for k in stride(from: min(12, (collapsed.count - i) / 2), through: 2, by: -1) {
                let firstStart = i
                let firstEnd = i + k
                let secondStart = firstEnd
                let secondEnd = secondStart + k
                guard secondEnd <= collapsed.count else { continue }
                // Skip degenerate all-blank blocks.
                let block = Array(collapsed[firstStart..<firstEnd])
                if block.allSatisfy(\.isEmpty) { continue }
                let next = Array(collapsed[secondStart..<secondEnd])
                if block == next {
                    // Drop the first copy entirely; let the loop pick up the
                    // second copy on the next iteration.
                    consumed = k
                    break blockScan
                }
            }
            if consumed == 1 {
                deduped.append(collapsed[i])
            }
            i += consumed
        }
        return deduped.joined(separator: "\n")
    }

    private func nextSequence(for key: StateKey) -> Int {
        let nextSeq = (seqByKey[key] ?? 0) + 1
        seqByKey[key] = nextSeq
        return nextSeq
    }

    func prune(activeSessionIds: Set<String>) {
        lastTextByKey = lastTextByKey.filter { activeSessionIds.contains($0.key.sessionId) }
        seqByKey = seqByKey.filter { activeSessionIds.contains($0.key.sessionId) }
    }
}
