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
        let text = handle.screenText(Self.screenReplaceMaxLines)
        guard !text.isEmpty else { return nil }
        guard text.count <= Self.screenReplaceDataLimit else { return nil }
        let key = StateKey(sessionId: sessionId, mode: mode)
        if !force {
            guard lastTextByKey[key] != text else { return nil }
        }

        lastTextByKey[key] = text
        let nextSeq = nextSequence(for: key)

        return .screenReplace(RemoteSessionScreenReplace(
            sessionId: sessionId,
            seq: nextSeq,
            format: .plain,
            data: text,
            cols: nil,
            rows: nil
        ))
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
