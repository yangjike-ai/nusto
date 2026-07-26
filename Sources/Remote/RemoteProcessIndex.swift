import Foundation

struct RemoteProcessIndex: Sendable {
    private let children: [Int32: [Int32]]
    private let names: [Int32: String]

    init(
        processes: [ProcInfo],
        metrics: RemotePublishMetrics = .shared
    ) {
        let metric = metrics.begin(.processIndex)
        var children: [Int32: [Int32]] = [:]
        var names: [Int32: String] = [:]
        for process in processes {
            children[process.ppid, default: []].append(process.pid)
            names[process.pid] = process.name.lowercased()
        }
        self.children = children
        self.names = names
        metrics.end(metric)
    }

    func detectAI(foregroundPID: Int32?) -> RemoteAIProcessKind? {
        guard let foregroundPID else { return nil }
        var stack = [foregroundPID]
        var sawCodex = false
        var sawKimi = false
        var sawGrok = false
        while let pid = stack.popLast() {
            let name = names[pid]
            switch name {
            case "claude":
                return .claude
            case "codex":
                sawCodex = true
            case "kimi", "kimi-code":
                sawKimi = true
            default:
                if Self.isGrokProcessName(name) {
                    sawGrok = true
                }
            }
            stack.append(contentsOf: children[pid] ?? [])
        }
        if sawCodex { return .codex }
        if sawGrok { return .grok }
        return sawKimi ? .kimi : nil
    }

    /// `p_comm` is capped by Darwin's MAXCOMLEN, so the official
    /// `grok-macos-aarch64` artifact can arrive as a truncated prefix.
    private static func isGrokProcessName(_ name: String?) -> Bool {
        guard let name else { return false }
        return name == "grok"
            || name == "grok-macos-aarch64"
            || name == "grok-macos-aarc"
            || name == "xai-grok-pager"
    }
}

protocol RemoteProcessSnapshotting: Sendable {
    func snapshotIndex() async -> RemoteProcessIndex
}

actor LiveRemoteProcessSnapshotter: RemoteProcessSnapshotting {
    private let metrics: RemotePublishMetrics

    init(metrics: RemotePublishMetrics = .shared) {
        self.metrics = metrics
    }

    func snapshotIndex() -> RemoteProcessIndex {
        let metric = metrics.begin(.processSnapshot)
        let processes = RemoteProcessTree.liveSysctlSnapshot()
        metrics.end(metric)
        return RemoteProcessIndex(processes: processes, metrics: metrics)
    }
}

struct ClosureRemoteProcessSnapshotter: RemoteProcessSnapshotting {
    let snapshot: @Sendable () -> [ProcInfo]
    let metrics: RemotePublishMetrics

    init(
        snapshot: @escaping @Sendable () -> [ProcInfo],
        metrics: RemotePublishMetrics = .shared
    ) {
        self.snapshot = snapshot
        self.metrics = metrics
    }

    func snapshotIndex() async -> RemoteProcessIndex {
        let metric = metrics.begin(.processSnapshot)
        let processes = snapshot()
        metrics.end(metric)
        return RemoteProcessIndex(processes: processes, metrics: metrics)
    }
}
