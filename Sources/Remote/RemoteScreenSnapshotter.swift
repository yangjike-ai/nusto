import Foundation

@MainActor
final class RemoteScreenSnapshotter {
    private var lastTextBySessionId: [String: String] = [:]
    private var seqBySessionId: [String: Int] = [:]

    func makeSnapshot(sessionId: String, handle: RemoteTerminalHandle) -> RemoteSessionOutputAppend? {
        let text = handle.visibleText()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard lastTextBySessionId[sessionId] != text else { return nil }

        lastTextBySessionId[sessionId] = text
        let nextSeq = (seqBySessionId[sessionId] ?? 0) + 1
        seqBySessionId[sessionId] = nextSeq

        return RemoteSessionOutputAppend(
            sessionId: sessionId,
            seq: nextSeq,
            stream: "system",
            text: text,
            style: "plain"
        )
    }

    func prune(activeSessionIds: Set<String>) {
        lastTextBySessionId = lastTextBySessionId.filter { activeSessionIds.contains($0.key) }
        seqBySessionId = seqBySessionId.filter { activeSessionIds.contains($0.key) }
    }
}
