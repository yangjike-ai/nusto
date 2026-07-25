import Foundation

actor RemoteSnapshotProcessor {
    private struct Key: Hashable {
        let sessionId: String
        let mode: RemoteScreenPublishMode
    }

    private struct RollbackState {
        let committedSequence: Int
        let previousSequence: Int?
    }

    private var rawByKey: [Key: String] = [:]
    private var normalizedByKey: [Key: String] = [:]
    private var sequenceByKey: [Key: Int] = [:]
    private var rollbackByKey: [Key: RollbackState] = [:]
    private let normalize: @Sendable (String) -> String
    private let metrics: RemotePublishMetrics

    init(
        normalize: @escaping @Sendable (String) -> String = {
            RemoteScreenSnapshotter.normalizeScrollback($0)
        },
        metrics: RemotePublishMetrics = .shared
    ) {
        self.normalize = normalize
        self.metrics = metrics
    }

    var cacheEntryCount: Int {
        Set(rawByKey.keys)
            .union(normalizedByKey.keys)
            .union(sequenceByKey.keys)
            .union(rollbackByKey.keys)
            .count
    }

    func process(
        sessionId: String,
        mode: RemoteScreenPublishMode,
        raw: String,
        grid: (cols: Int, rows: Int)?,
        force: Bool
    ) -> RemoteScreenSnapshot? {
        let key = Key(sessionId: sessionId, mode: mode)
        if !force, rawByKey[key] == raw {
            return nil
        }
        let previousSequence = sequenceByKey[key]
        rawByKey[key] = raw

        let normalizeMetric = metrics.begin(.normalize)
        let normalized: String
        switch mode {
        case .plainAppend:
            normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        case .plainScreenReplace:
            normalized = normalize(raw)
        case .vtScreenReplace:
            normalized = raw
        }
        metrics.end(normalizeMetric)

        guard !normalized.isEmpty else { return nil }
        if !force, normalizedByKey[key] == normalized {
            return nil
        }

        switch mode {
        case .plainAppend:
            guard normalized.count <= RemoteScreenSnapshotter.plainAppendTextLimit else { return nil }
            normalizedByKey[key] = normalized
            let sequence = nextSequence(for: key)
            rollbackByKey[key] = RollbackState(
                committedSequence: sequence,
                previousSequence: previousSequence
            )
            return .plainAppend(RemoteSessionOutputAppend(
                sessionId: sessionId,
                seq: sequence,
                stream: "system",
                text: normalized,
                style: "plain"
            ))
        case .plainScreenReplace:
            guard normalized.count <= RemoteScreenSnapshotter.screenReplaceDataLimit else { return nil }
            normalizedByKey[key] = normalized
            let sequence = nextSequence(for: key)
            rollbackByKey[key] = RollbackState(
                committedSequence: sequence,
                previousSequence: previousSequence
            )
            return .screenReplace(RemoteSessionScreenReplace(
                sessionId: sessionId,
                seq: sequence,
                format: .plain,
                data: normalized,
                cols: grid?.cols,
                rows: grid?.rows
            ))
        case .vtScreenReplace:
            guard normalized.utf8.count <= RemoteScreenSnapshotter.screenReplaceDataLimit else { return nil }
            normalizedByKey[key] = normalized
            let sequence = nextSequence(for: key)
            rollbackByKey[key] = RollbackState(
                committedSequence: sequence,
                previousSequence: previousSequence
            )
            return .screenReplace(RemoteSessionScreenReplace(
                sessionId: sessionId,
                seq: sequence,
                format: .vt,
                data: normalized,
                cols: grid?.cols,
                rows: grid?.rows
            ))
        }
    }

    func prune(activeSessionIds: Set<String>) {
        rawByKey = rawByKey.filter { activeSessionIds.contains($0.key.sessionId) }
        normalizedByKey = normalizedByKey.filter { activeSessionIds.contains($0.key.sessionId) }
        sequenceByKey = sequenceByKey.filter { activeSessionIds.contains($0.key.sessionId) }
        rollbackByKey = rollbackByKey.filter { activeSessionIds.contains($0.key.sessionId) }
    }

    func discard(
        sessionId: String,
        mode: RemoteScreenPublishMode,
        snapshot: RemoteScreenSnapshot?
    ) {
        let key = Key(sessionId: sessionId, mode: mode)
        guard let snapshot else {
            rawByKey.removeValue(forKey: key)
            normalizedByKey.removeValue(forKey: key)
            rollbackByKey.removeValue(forKey: key)
            return
        }
        let snapshotSequence: Int
        switch snapshot {
        case .plainAppend(let payload):
            guard payload.sessionId == sessionId else { return }
            snapshotSequence = payload.seq
        case .screenReplace(let payload):
            guard payload.sessionId == sessionId else { return }
            snapshotSequence = payload.seq
        }
        guard sequenceByKey[key] == snapshotSequence,
              let rollback = rollbackByKey[key],
              rollback.committedSequence == snapshotSequence else { return }

        rawByKey.removeValue(forKey: key)
        normalizedByKey.removeValue(forKey: key)
        if let previousSequence = rollback.previousSequence {
            sequenceByKey[key] = previousSequence
        } else {
            sequenceByKey.removeValue(forKey: key)
        }
        rollbackByKey.removeValue(forKey: key)
    }

    private func nextSequence(for key: Key) -> Int {
        let currentSequence: Int
        switch key.mode {
        case .plainAppend:
            currentSequence = sequenceByKey[key] ?? 0
        case .plainScreenReplace, .vtScreenReplace:
            currentSequence = [
                sequenceByKey[Key(sessionId: key.sessionId, mode: .plainScreenReplace)] ?? 0,
                sequenceByKey[Key(sessionId: key.sessionId, mode: .vtScreenReplace)] ?? 0
            ].max() ?? 0
        }
        let sequence = currentSequence + 1
        sequenceByKey[key] = sequence
        return sequence
    }
}
