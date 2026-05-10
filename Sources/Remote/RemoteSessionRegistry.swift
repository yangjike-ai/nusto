import Foundation

@MainActor
final class RemoteSessionRegistry: ObservableObject {
    private var terminals: [UUID: RemoteTerminalHandle] = [:]
    private let processSnapshot: () -> [ProcInfo]
    private let now: () -> Date

    init(
        processSnapshot: @escaping () -> [ProcInfo] = RemoteProcessTree.liveSysctlSnapshot,
        now: @escaping () -> Date = Date.init
    ) {
        self.processSnapshot = processSnapshot
        self.now = now
    }

    func upsertTerminal(_ handle: RemoteTerminalHandle) {
        terminals[handle.paneId] = handle
        objectWillChange.send()
    }

    func removeTerminal(paneId: UUID) {
        terminals.removeValue(forKey: paneId)
        objectWillChange.send()
    }

    func containsTerminal(paneId: UUID) -> Bool {
        terminals[paneId] != nil
    }

    func currentAISessions() -> [RemoteSessionDescriptor] {
        let processes = processSnapshot()
        return terminals.values
            .compactMap { handle -> RemoteSessionDescriptor? in
                guard let kind = RemoteProcessTree.detectAI(
                    foregroundPID: handle.foregroundPID(),
                    processes: processes
                ) else { return nil }
                return RemoteSessionDescriptor(
                    sessionId: Self.sessionId(for: handle.paneId),
                    title: handle.title.isEmpty ? kind.title : handle.title,
                    kind: kind.sessionKind,
                    status: .waiting,
                    lastActiveAt: Self.iso8601(now()),
                    capabilities: [.text, .enter, .escape],
                    workspaceName: handle.workspaceName,
                    cwd: handle.cwd().map(Self.abbreviateHomeDirectory)
                )
            }
            .sorted { $0.sessionId < $1.sessionId }
    }

    func handle(forSessionId sessionId: String) -> RemoteTerminalHandle? {
        guard let paneId = Self.paneId(fromSessionId: sessionId),
              let handle = terminals[paneId] else { return nil }
        let kind = RemoteProcessTree.detectAI(
            foregroundPID: handle.foregroundPID(),
            processes: processSnapshot()
        )
        return kind == nil ? nil : handle
    }

    static func sessionId(for paneId: UUID) -> String {
        "pane_\(paneId.uuidString.lowercased())"
    }

    static func paneId(fromSessionId sessionId: String) -> UUID? {
        guard sessionId.hasPrefix("pane_") else { return nil }
        return UUID(uuidString: String(sessionId.dropFirst(5)))
    }

    private static func iso8601(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    private static func abbreviateHomeDirectory(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}

struct RemoteTerminalHandle {
    let paneId: UUID
    let title: String
    let workspaceName: String
    let foregroundPID: @MainActor () -> Int32?
    let cwd: @MainActor () -> String?
    let visibleText: @MainActor () -> String
    let screenText: @MainActor (_ maxLines: Int) -> String
    /// Current grid size (cols, rows) of the underlying ghostty surface.
    /// Returned to the phone so xterm renders at the same width as the Mac
    /// pane. nil while the surface is being torn down.
    let gridSize: @MainActor () -> (cols: Int, rows: Int)?
    let injectInput: @MainActor (RemoteInput) -> Void
}

extension RemoteTerminalHandle {
    @MainActor
    static func live(paneId: UUID, title: String, workspaceName: String, view: GhosttyTerminalView) -> RemoteTerminalHandle {
        RemoteTerminalHandle(
            paneId: paneId,
            title: title,
            workspaceName: workspaceName,
            foregroundPID: { [weak view] in view?.remoteForegroundPID() },
            cwd: { PaneAIRegistry.shared.cwd(forPaneId: paneId) },
            visibleText: { [weak view] in view?.remoteVisibleTextSnapshot() ?? "" },
            screenText: { [weak view] maxLines in view?.remoteScreenSnapshot(maxLines: maxLines) ?? "" },
            gridSize: { [weak view] in view?.remoteGridSize() },
            injectInput: { [weak view] input in view?.injectRemoteInput(input) }
        )
    }

    @MainActor
    static func fake(
        paneId: UUID,
        title: String,
        workspaceName: String = "Workspace",
        foregroundPID: Int32?,
        visibleText: String,
        screenText: String? = nil,
        cwd: String? = nil,
        gridSize: (cols: Int, rows: Int)? = nil,
        injected: (@MainActor (RemoteInput) -> Void)? = nil
    ) -> RemoteTerminalHandle {
        let injectInput: @MainActor (RemoteInput) -> Void = injected ?? { _ in }
        let resolvedScreenText: String = screenText ?? visibleText
        return RemoteTerminalHandle(
            paneId: paneId,
            title: title,
            workspaceName: workspaceName,
            foregroundPID: { foregroundPID },
            cwd: { cwd },
            visibleText: { visibleText },
            screenText: { _ in resolvedScreenText },
            gridSize: { gridSize },
            injectInput: injectInput
        )
    }
}
