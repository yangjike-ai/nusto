import Foundation

enum RemoteScreenPublishMode: Equatable, Hashable, Sendable {
    case plainAppend
    case plainScreenReplace
    case vtScreenReplace
}

enum RemoteScreenSnapshot: Equatable, Sendable {
    case plainAppend(RemoteSessionOutputAppend)
    case screenReplace(RemoteSessionScreenReplace)
}

@MainActor
final class RemoteScreenSnapshotter {
    nonisolated static let plainAppendTextLimit = 65_536
    nonisolated static let screenReplaceDataLimit = 524_288
    nonisolated static let screenReplaceMaxLines = 500

    private let processor: RemoteSnapshotProcessor
    private let metrics: RemotePublishMetrics

    init(
        processor: RemoteSnapshotProcessor? = nil,
        metrics: RemotePublishMetrics = .shared
    ) {
        self.processor = processor ?? RemoteSnapshotProcessor(metrics: metrics)
        self.metrics = metrics
    }

    func makeSnapshot(
        sessionId: String,
        handle: RemoteTerminalHandle,
        mode: RemoteScreenPublishMode = .plainAppend,
        force: Bool = false
    ) async -> RemoteScreenSnapshot? {
        let copyMetric = metrics.begin(.ghosttyTextCopy)
        let raw: String
        let grid: (cols: Int, rows: Int)?
        switch mode {
        case .plainAppend:
            raw = handle.visibleText()
            grid = nil
        case .plainScreenReplace:
            raw = handle.screenText(Self.screenReplaceMaxLines)
            grid = handle.gridSize()
        case .vtScreenReplace:
            raw = handle.vtScreenText()
            grid = handle.gridSize()
        }
        metrics.end(copyMetric)

        return await processor.process(
            sessionId: sessionId,
            mode: mode,
            raw: raw,
            grid: grid,
            force: force
        )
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
    nonisolated static func normalizeScrollback(_ text: String) -> String {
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

    func prune(activeSessionIds: Set<String>) async {
        await processor.prune(activeSessionIds: activeSessionIds)
    }

    func discard(
        sessionId: String,
        mode: RemoteScreenPublishMode,
        snapshot: RemoteScreenSnapshot?
    ) async {
        await processor.discard(
            sessionId: sessionId,
            mode: mode,
            snapshot: snapshot
        )
    }
}
