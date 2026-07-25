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
        while let pid = stack.popLast() {
            switch names[pid] {
            case "claude":
                return .claude
            case "codex":
                sawCodex = true
            case "kimi", "kimi-code":
                sawKimi = true
            default:
                break
            }
            stack.append(contentsOf: children[pid] ?? [])
        }
        if sawCodex { return .codex }
        return sawKimi ? .kimi : nil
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
