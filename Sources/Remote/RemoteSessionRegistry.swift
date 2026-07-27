import Foundation

@MainActor
final class RemoteSessionRegistry: ObservableObject {
    private var terminals: [UUID: RemoteTerminalHandle] = [:]
    private var stableFields: [UUID: StableSessionFields] = [:]
    private var registrationGenerations: [UUID: UInt64] = [:]
    private var lastRegistrationGeneration: UInt64 = 0
    private let processSnapshotter: any RemoteProcessSnapshotting
    private let now: () -> Date

    init(
        processSnapshotter: any RemoteProcessSnapshotting = LiveRemoteProcessSnapshotter(),
        now: @escaping () -> Date = Date.init
    ) {
        self.processSnapshotter = processSnapshotter
        self.now = now
    }

    init(
        processSnapshot: @escaping @Sendable () -> [ProcInfo],
        now: @escaping () -> Date = Date.init,
        metrics: RemotePublishMetrics = .shared
    ) {
        self.processSnapshotter = ClosureRemoteProcessSnapshotter(
            snapshot: processSnapshot,
            metrics: metrics
        )
        self.now = now
    }

    func upsertTerminal(_ handle: RemoteTerminalHandle) {
        lastRegistrationGeneration += 1
        terminals[handle.paneId] = handle
        registrationGenerations[handle.paneId] = lastRegistrationGeneration
        stableFields[handle.paneId] = StableSessionFields(
            title: handle.title,
            workspaceName: handle.workspaceName
        )
        objectWillChange.send()
    }

    func removeTerminal(paneId: UUID) {
        terminals.removeValue(forKey: paneId)
        registrationGenerations.removeValue(forKey: paneId)
        stableFields.removeValue(forKey: paneId)
        objectWillChange.send()
    }

    func containsTerminal(paneId: UUID) -> Bool {
        terminals[paneId] != nil
    }

    func currentSessions() async -> [RemoteSessionDescriptor] {
        let handles = terminals.values.compactMap { handle -> CapturedTerminal? in
            guard let stable = stableFields[handle.paneId],
                  let registrationGeneration = registrationGenerations[handle.paneId] else { return nil }
            return CapturedTerminal(
                paneId: handle.paneId,
                registrationGeneration: registrationGeneration,
                stable: stable,
                foregroundPID: handle.foregroundPID(),
                cwd: handle.cwd(),
                tabName: handle.tabName()
            )
        }
        let processIndex = await processSnapshotter.snapshotIndex()
        return handles
            .filter { registrationGenerations[$0.paneId] == $0.registrationGeneration }
            .map { handle -> RemoteSessionDescriptor in
                let source: RemoteSessionSource
                if let aiKind = processIndex.detectAI(foregroundPID: handle.foregroundPID) {
                    source = .ai(aiKind)
                } else {
                    source = .shell
                }
                let resolvedTitle = handle.stable.title.isEmpty ? source.defaultTitle : handle.stable.title
                return RemoteSessionDescriptor(
                    sessionId: Self.sessionId(for: handle.paneId),
                    title: resolvedTitle,
                    kind: source.sessionKind,
                    status: .waiting,
                    lastActiveAt: Self.iso8601(now()),
                    capabilities: [.text, .enter, .stop, .escape, .arrowUp, .arrowDown, .arrowLeft, .arrowRight],
                    workspaceName: handle.stable.workspaceName,
                    cwd: handle.cwd.map(Self.abbreviateHomeDirectory),
                    tabName: handle.tabName
                )
            }
            .sorted { $0.sessionId < $1.sessionId }
    }

    func handle(forSessionId sessionId: String) -> RemoteTerminalHandle? {
        registeredHandle(forSessionId: sessionId)?.handle
    }

    func registeredHandle(forSessionId sessionId: String) -> RemoteTerminalRegistration? {
        guard let paneId = Self.paneId(fromSessionId: sessionId) else { return nil }
        guard let handle = terminals[paneId],
              let registrationGeneration = registrationGenerations[paneId] else { return nil }
        return RemoteTerminalRegistration(
            paneId: paneId,
            registrationGeneration: registrationGeneration,
            handle: handle
        )
    }

    func isCurrent(_ registration: RemoteTerminalRegistration) -> Bool {
        registrationGenerations[registration.paneId] == registration.registrationGeneration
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

    private struct CapturedTerminal: Sendable {
        let paneId: UUID
        let registrationGeneration: UInt64
        let stable: StableSessionFields
        let foregroundPID: Int32?
        let cwd: String?
        let tabName: String?
    }

    private struct StableSessionFields: Sendable {
        let title: String
        let workspaceName: String
    }
}

struct RemoteTerminalRegistration {
    fileprivate let paneId: UUID
    fileprivate let registrationGeneration: UInt64
    let handle: RemoteTerminalHandle
}

struct RemoteTerminalHandle {
    let paneId: UUID
    let title: String
    let workspaceName: String
    /// Resolves the containing workspace tab's current name on every call.
    /// Deliberately a closure (not a snapshot): tabs can be renamed at any
    /// time and the rename must reach the phone on the next publish tick.
    let tabName: @MainActor () -> String?
    let foregroundPID: @MainActor () -> Int32?
    let cwd: @MainActor () -> String?
    let visibleText: @MainActor () -> String
    let screenText: @MainActor (_ maxLines: Int) -> String
    let vtScreenText: @MainActor () -> String
    /// Current grid size (cols, rows) of the underlying ghostty surface.
    /// Returned to the phone so xterm renders at the same width as the Mac
    /// pane. nil while the surface is being torn down.
    let gridSize: @MainActor () -> (cols: Int, rows: Int)?
    let injectInput: @MainActor (RemoteInput) -> Void
}

extension RemoteTerminalHandle {
    @MainActor
    static func live(
        paneId: UUID,
        title: String,
        workspaceName: String,
        tabName: @escaping @MainActor () -> String? = { nil },
        view: GhosttyTerminalView
    ) -> RemoteTerminalHandle {
        RemoteTerminalHandle(
            paneId: paneId,
            title: title,
            workspaceName: workspaceName,
            tabName: tabName,
            foregroundPID: { [weak view] in view?.remoteForegroundPID() },
            cwd: { PaneAIRegistry.shared.cwd(forPaneId: paneId) },
            visibleText: { [weak view] in view?.remoteVisibleTextSnapshot() ?? "" },
            screenText: { [weak view] maxLines in view?.remoteScreenSnapshot(maxLines: maxLines) ?? "" },
            vtScreenText: { [weak view] in view?.remoteVTScreenSnapshot() ?? "" },
            gridSize: { [weak view] in view?.remoteGridSize() },
            injectInput: { [weak view] input in view?.injectRemoteInput(input) }
        )
    }

    @MainActor
    static func fake(
        paneId: UUID,
        title: String,
        workspaceName: String = "Workspace",
        tabName: (@MainActor () -> String?)? = nil,
        foregroundPID: Int32?,
        visibleText: String,
        screenText: String? = nil,
        vtScreenText: String? = nil,
        cwd: String? = nil,
        gridSize: (cols: Int, rows: Int)? = nil,
        injected: (@MainActor (RemoteInput) -> Void)? = nil
    ) -> RemoteTerminalHandle {
        let injectInput: @MainActor (RemoteInput) -> Void = injected ?? { _ in }
        let resolvedScreenText: String = screenText ?? visibleText
        let resolvedVTScreenText: String = vtScreenText ?? resolvedScreenText
        return RemoteTerminalHandle(
            paneId: paneId,
            title: title,
            workspaceName: workspaceName,
            tabName: tabName ?? { nil },
            foregroundPID: { foregroundPID },
            cwd: { cwd },
            visibleText: { visibleText },
            screenText: { _ in resolvedScreenText },
            vtScreenText: { resolvedVTScreenText },
            gridSize: { gridSize },
            injectInput: injectInput
        )
    }
}
