import Darwin
import Foundation

struct ProcInfo: Equatable, Sendable {
    let pid: Int32
    let ppid: Int32
    let name: String
}

enum RemoteAIProcessKind: Equatable, Sendable {
    case claude
    case codex
    case kimi
    case grok

    var sessionKind: RemoteSessionKind {
        switch self {
        case .claude: .claudeCode
        case .codex: .codex
        case .kimi: .kimi
        case .grok: .grok
        }
    }

    var title: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .kimi: "Kimi"
        case .grok: "Grok"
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
