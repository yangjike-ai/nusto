import Darwin
import Foundation

struct ProcInfo: Equatable {
    let pid: Int32
    let ppid: Int32
    let name: String
}

enum RemoteAIProcessKind: Equatable {
    case claude
    case codex

    var sessionKind: RemoteSessionKind {
        switch self {
        case .claude: .claudeCode
        case .codex: .codex
        }
    }

    var title: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        }
    }
}

enum RemoteSessionSource: Equatable {
    case ai(RemoteAIProcessKind)
    case shell

    var sessionKind: RemoteSessionKind {
        switch self {
        case .ai(let kind): kind.sessionKind
        case .shell: .shell
        }
    }

    var defaultTitle: String {
        switch self {
        case .ai(let kind): kind.title
        case .shell: "shell"
        }
    }

    var isAI: Bool {
        if case .ai = self { return true }
        return false
    }
}

enum RemoteProcessTree {
    static func detectAI(foregroundPID: Int32?, processes: [ProcInfo]) -> RemoteAIProcessKind? {
        guard let foregroundPID else { return nil }
        var children: [Int32: [Int32]] = [:]
        var names: [Int32: String] = [:]
        for proc in processes {
            children[proc.ppid, default: []].append(proc.pid)
            names[proc.pid] = proc.name.lowercased()
        }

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

    static func liveSysctlSnapshot() -> [ProcInfo] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        let count = size / stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        let read = procs.withUnsafeMutableBytes { buf -> Int32 in
            var sz = buf.count
            return sysctl(&mib, 4, buf.baseAddress, &sz, nil, 0)
        }
        guard read == 0 else { return [] }
        return procs.compactMap { p in
            let pid = p.kp_proc.p_pid
            guard pid > 0 else { return nil }
            let ppid = p.kp_eproc.e_ppid
            let name: String = withUnsafeBytes(of: p.kp_proc.p_comm) { raw in
                let bytes = raw.bindMemory(to: CChar.self)
                guard let base = bytes.baseAddress else { return "" }
                return String(cString: base)
            }
            return ProcInfo(pid: pid, ppid: ppid, name: name)
        }
    }
}
