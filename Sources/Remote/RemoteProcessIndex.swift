import Foundation

struct RemoteProcessIndex: Sendable {
    private let children: [Int32: [Int32]]
    private let names: [Int32: String]

    init(processes: [ProcInfo]) {
        var children: [Int32: [Int32]] = [:]
        var names: [Int32: String] = [:]
        for process in processes {
            children[process.ppid, default: []].append(process.pid)
            names[process.pid] = process.name.lowercased()
        }
        self.children = children
        self.names = names
    }

    func detectAI(foregroundPID: Int32?) -> RemoteAIProcessKind? {
        guard let foregroundPID else { return nil }
        var stack = [foregroundPID]
        var sawCodex = false
        while let pid = stack.popLast() {
            switch names[pid] {
            case "claude":
                return .claude
            case "codex":
                sawCodex = true
            default:
                break
            }
            stack.append(contentsOf: children[pid] ?? [])
        }
        return sawCodex ? .codex : nil
    }
}

protocol RemoteProcessSnapshotting: Sendable {
    func snapshotIndex() async -> RemoteProcessIndex
}

actor LiveRemoteProcessSnapshotter: RemoteProcessSnapshotting {
    func snapshotIndex() -> RemoteProcessIndex {
        RemoteProcessIndex(processes: RemoteProcessTree.liveSysctlSnapshot())
    }
}

struct ClosureRemoteProcessSnapshotter: RemoteProcessSnapshotting {
    let snapshot: @Sendable () -> [ProcInfo]

    func snapshotIndex() async -> RemoteProcessIndex {
        RemoteProcessIndex(processes: snapshot())
    }
}
