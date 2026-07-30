// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

@preconcurrency import AppKit
import Combine
import Foundation
import WebKit

/// Pure attention-routing decision. Computed from `(isAppActive,
/// paneIsVisible)` so the routing logic is testable without standing
/// up a real AppModel / AppKit session.
struct AttentionDecision: Equatable {
    let setRedDot: Bool
    let postNotification: Bool

    static func compute(isAppActive: Bool, paneIsVisible: Bool) -> AttentionDecision {
        // App active + the pane is on screen → user can see it,
        // no need for a badge or banner.
        if isAppActive && paneIsVisible {
            return AttentionDecision(setRedDot: false, postNotification: false)
        }
        // Otherwise: red dot always; notification only when backgrounded.
        return AttentionDecision(
            setRedDot: true,
            postNotification: !isAppActive
        )
    }
}

enum GrokTrackingState: Equatable {
    case disabled
    case installing
    case active
    case invalidHome
    case failed(String)
}

struct GrokAttentionNotificationCopy: Equatable {
    static let titleKey = "grok.notification.title"
    static let permissionBodyKey = "grok.notification.permission"
    static let errorBodyKey = "grok.notification.error"

    let title: String
    let body: String

    static func content(for attention: GrokAttentionKind) -> Self {
        return Self(
            title: localized(titleKey),
            body: localized(bodyKey(for: attention))
        )
    }

    static func bodyKey(for attention: GrokAttentionKind) -> String {
        attention == .permissionPrompt ? permissionBodyKey : errorBodyKey
    }

    private static func localized(_ key: String) -> String {
        String(localized: String.LocalizationValue(key))
    }
}

private struct PendingGrokOSCCandidate {
    let sessionID: GrokExternalSessionID
    let turnGeneration: UInt64
    let candidate: GrokOSCCompletionCandidate
    let observedAt: Date
}

@MainActor
final class AppModel: ObservableObject {
    let workspaces: WorkspaceController
    @Published var settings: SettingsModel
    /// Non-nil while a workspace close is staged behind the AI-session
    /// confirmation modal. ContentView observes this and renders the
    /// modal while it's set; user choice clears it via `confirm…` /
    /// `cancelPendingWorkspaceClose()`.
    @Published var pendingWorkspaceClose: PendingWorkspaceClose?
    /// Non-nil while a tab close is staged behind the AI-session
    /// confirmation modal. Mirrors `pendingWorkspaceClose` for tab scope.
    @Published var pendingTabClose: PendingTabClose?
    /// Non-nil while a transient footer toast is visible. Set via
    /// `showFooterToast(_:duration:)`; auto-clears after the duration.
    @Published var footerToast: FooterToast?
    /// Plan 3 §A.6: drives the one-time onboarding hint that floats over
    /// the focused pane the first time the user reaches 2+ total panes.
    /// Cleared automatically 3s after first display; UserDefaults flag
    /// prevents re-showing across launches.
    @Published var paneCloseHintVisible: Bool = false
    /// Plan 3 §A.7: drives the bottom-of-window UndoCloseToast.
    @Published var undoCloseToastVisible: Bool = false
    @Published var undoCloseSecondsRemaining: Int = 5
    @Published var undoCloseCount: Int = 1
    private var undoCloseTimerTask: Task<Void, Never>?
    /// Plan 3 §A.7: holds the most recent close (single or batch) for
    /// 5 seconds. `popForRestore()` returns the captured snapshots if
    /// undo fires within the window; otherwise the buffer's `onFinalize`
    /// closure kills the quarantined PTYs.
    lazy var paneUndoBuffer: PaneUndoBuffer = PaneUndoBuffer { [weak self] slot in
        self?.finalizePaneUndoSlot(slot)
    }
    /// Set true at the end of init once persisted workspaces have been
    /// hydrated and core controllers are wired. The Finder service handler
    /// uses this to defer cold-launch actions that arrive before hydration
    /// finishes.
    @Published private(set) var isReady: Bool = false
    private var footerToastTask: Task<Void, Never>?
    let quotaPoller: QuotaPoller
    let grokBillingController: GrokBillingController
    @Published private(set) var grokBillingState: GrokBillingLoadState = .disabled
    @Published private(set) var grokHomeSelection: GrokHomeSelection?
    @Published private(set) var grokHomeDiagnostic: String?
    @Published private(set) var grokTrackingState: GrokTrackingState = .disabled
    let memoryStore: MemoryStore
    let paletteHost = PaletteHostController()
    private let remoteStorage: RemoteController?
    var remote: RemoteController {
        guard let remoteStorage else {
            preconditionFailure("RemoteController is unavailable for this app model")
        }
        return remoteStorage
    }
    let update: UpdateController
    let heartbeat: HeartbeatController
    let paneAIPoller = PaneAIPoller()
    let taskNotifier = TaskCompletionNotifier()
    /// Per-pid Unix socket listener for JSON-RPC browser verbs.
    /// Spun up at app launch (T29); the bundled `nusto-mcp` binary
    /// connects via `NUSTO_BROWSER_SOCKET` (T28).
    let browserSocketServer = BrowserSocketServer()
    /// Verb router behind `browserSocketServer.handler`. Holds weak
    /// refs to the workspace + AI registries so resolution rules
    /// match the live UI state.
    private var browserDispatcher: BrowserVerbDispatcher?
    /// Tracks which panes currently have an `NUSTO_AGENT_SESSION_ID`
    /// sidecar file on disk so we only write/delete on edges.
    private var sidecarPanesWritten: Set<UUID> = []
    private(set) var claudeTranscriptScanner: ClaudeTranscriptScanner!
    private(set) var claudeEventListener: NustoClaudeEventListener!
    private(set) var codexRolloutScanner: CodexRolloutScanner!
    private(set) var kimiWireScanner: KimiWireScanner!
    private let persistence: WorkspacePersistence
    private let settingsStore: SettingsStore
    private let startsBackgroundServices: Bool
    private let automaticUserDefaults: UserDefaults
    private let allowsAutomaticUserDefaultsWrites: Bool
    private var contextStores: [UUID: ContextInventoryStore] = [:]
    private var cancellables: Set<AnyCancellable> = []
    /// Re-reads `~/.codex/config.toml` and `~/.claude/settings.json` every
    /// few seconds so a `/effort` change (or any persistent config edit)
    /// flows into the footer without requiring an app restart.
    private var configReloadTimer: Timer?
    private var becomeActiveObserver: NSObjectProtocol?
    private var resignActiveObserver: NSObjectProtocol?
    private var closePaneObserver: NSObjectProtocol?
    private var closeOtherPanesObserver: NSObjectProtocol?
    private var closeAllPanesObserver: NSObjectProtocol?
    private var newPaneObserver: NSObjectProtocol?
    private var undoClosePaneObserver: NSObjectProtocol?
    private var updateHeartbeatStarted: Bool
    private let grokHookInstallerFactory:
        @MainActor (GrokHomeSelection) -> any GrokHookInstalling
    private var grokHookInstaller: (any GrokHookInstalling)?
    private var grokHookListener: GrokHookEventListener?
    private var grokBillingRefreshTask: Task<Void, Never>?
    private var grokUpdateTasks: [GrokExternalSessionID: Task<Void, Never>] = [:]
    private var grokLifecycleStore = GrokLifecycleStore()
    private var grokPaneBySession: [GrokExternalSessionID: UUID] = [:]
    private var grokSessionByPane: [UUID: GrokExternalSessionID] = [:]
    private var grokCompletionCoordinator = GrokCompletionCoordinator()
    private var grokCompletionGraceTasks: [UUID: Task<Void, Never>] = [:]
    private var grokCompletionKeysByPane: [UUID: GrokCompletionCorrelationKey] = [:]
    private var grokCompletionShouldNotify: [GrokCompletionCorrelationKey: Bool] = [:]
    private var pendingGrokOSCCandidatesByPane: [UUID: PendingGrokOSCCandidate] = [:]
    private var appliedGrokTrackingGeneration: UUID?
    private var appliedGrokTrackingEnabled = false
    private var appliedGrokBillingGeneration: UUID?
    private var appliedGrokBillingEnabled = false

    static var defaultStartsBackgroundServices: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    }

    init(
        persistence: WorkspacePersistence = WorkspacePersistence(),
        settingsStore: SettingsStore = SettingsStore(),
        startsBackgroundServices: Bool = AppModel.defaultStartsBackgroundServices,
        initialState: WorkspacePersistenceFile? = nil,
        automaticUserDefaults: UserDefaults = .standard,
        allowsAutomaticUserDefaultsWrites: Bool = true,
        loadsConfigurationDefaults: Bool = true,
        configurationDefaultsLoader: (@MainActor @Sendable () -> Void)? = nil,
        setsUpTaskNotifications: Bool = true,
        constructsRemoteController: Bool = true,
        liveRemoteControllerFactory: @MainActor () -> RemoteController = { RemoteController() },
        memoryStore: MemoryStore? = nil,
        grokBillingController: GrokBillingController = GrokBillingController(),
        grokHookInstallerFactory: @escaping @MainActor (GrokHomeSelection)
            -> any GrokHookInstalling = { GrokHookInstaller(grokHome: $0) },
        updateController: UpdateController? = nil,
        startsHeartbeatAutomatically: Bool? = nil
    ) {
        let resolvedStartsHeartbeatAutomatically = startsHeartbeatAutomatically
            ?? startsBackgroundServices
        self.updateHeartbeatStarted = resolvedStartsHeartbeatAutomatically
        self.remoteStorage = constructsRemoteController ? liveRemoteControllerFactory() : nil
        let resolvedUpdateController = updateController ?? UpdateController()
        self.update = resolvedUpdateController
        self.heartbeat = HeartbeatController(updateSink: resolvedUpdateController)
        self.persistence = persistence
        self.settingsStore = settingsStore
        self.startsBackgroundServices = startsBackgroundServices
        self.quotaPoller = QuotaPoller(startsAutomatically: startsBackgroundServices)
        self.grokBillingController = grokBillingController
        self.grokHookInstallerFactory = grokHookInstallerFactory
        self.memoryStore = memoryStore ?? MemoryStore(startsBackgroundServices: startsBackgroundServices)
        self.automaticUserDefaults = automaticUserDefaults
        self.allowsAutomaticUserDefaultsWrites = allowsAutomaticUserDefaultsWrites
        let restored = initialState ?? (try? persistence.load()) ?? .init(workspaces: [], activeId: nil)
        // Restored workspaces may include browser panes bonded to agent
        // terminals that no longer exist (terminal pane was deleted
        // before the prior shutdown, or the bonded paneId never made it
        // back into the tree). Reset orphans to .free *before* handing
        // the list to the controller so the swatch / ownership UI matches
        // reality on the first publish.
        let reconciledWorkspaces = WorkspaceController
            .reconcilingBrowserOwnership(in: restored.workspaces)
        self.workspaces = WorkspaceController(initial: reconciledWorkspaces)
        if let active = restored.activeId { self.workspaces.activate(id: active) }
        self.settings = settingsStore.load()
        remoteStorage?.onSettingsChange = { [weak self] remote in
            self?.settings.remote = remote
            self?.saveState()
        }
        if startsBackgroundServices, let remoteStorage {
            remoteStorage.apply(settings: self.settings.remote)
        }
        heartbeat.apply(acceptBetaUpdates: self.settings.general.acceptBetaUpdates)
        heartbeat.apply(settings: self.settings.remote)
        if resolvedStartsHeartbeatAutomatically {
            heartbeat.start(settings: self.settings.remote)
        }
        // SwiftUI's @EnvironmentObject only tracks AppModel itself, not
        // WorkspaceController hanging off it. Without this republish, a
        // pane split / close / focus mutates WorkspaceController and the
        // UI doesn't redraw until something else (e.g. opening atlas)
        // forces a re-render. Forward objectWillChange so any view
        // observing AppModel sees workspace changes immediately.
        workspaces.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
                // objectWillChange fires BEFORE the @Published assignment
                // commits, so reading focusedPaneId here would still see
                // the pre-mutation value. Defer one runloop hop so the
                // sync reads the post-mutation focus — otherwise the
                // registry stays one focus-change behind and busy→idle
                // transitions get incorrectly suppressed (looks like the
                // pane is still focused when the user has already moved).
                DispatchQueue.main.async { [weak self] in
                    self?.syncFocusToRegistry()
                }
            }
            .store(in: &cancellables)
        // Initial sync so the registry knows the focused pane on launch.
        syncFocusToRegistry()
        remoteStorage?.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        quotaPoller.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        if let remoteStorage {
            Publishers.CombineLatest3(
                quotaPoller.$snapshot,
                quotaPoller.$status,
                quotaPoller.$freshness
            )
            .sink { [weak self, weak remoteStorage] snapshot, status, freshness in
                remoteStorage?.updateQuota(
                    snapshot: snapshot,
                    status: status,
                    freshness: freshness,
                    grokState: self?.grokBillingState ?? .disabled
                )
            }
            .store(in: &cancellables)
        }
        update.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        heartbeat.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Keep MemoryStore's scope in sync with the user's atlas
        // settings + the current set of workspace cwds. Atlas
        // refresh() reads this whenever it scans.
        resolveGrokHome(from: settings.quota)
        recomputeAtlasScope()
        // Re-derive on settings or workspace changes.
        $settings
            .sink { [weak self] new in
                self?.applyGrokConfiguration(new.quota)
                self?.applyAtlasScope(from: new.atlas)
                if self?.startsBackgroundServices == true {
                    self?.remoteStorage?.apply(settings: new.remote)
                }
                self?.heartbeat.apply(acceptBetaUpdates: new.general.acceptBetaUpdates)
                self?.heartbeat.apply(settings: new.remote)
            }
            .store(in: &cancellables)
        workspaces.$workspaces
            .sink { [weak self] _ in self?.recomputeAtlasScope() }
            .store(in: &cancellables)

        // Plan 3 §A.6: one-time onboarding hint when total pane count
        // crosses to 2+. Watching $workspaces is the catch-all spawn
        // hook — fires for every split (terminal/browser), restore-from-
        // disk, demo-injected panes, and future spawn paths without
        // having to thread notePaneSpawned() through each call site.
        workspaces.$workspaces
            .map { wss in wss.map { $0.tabs.map { $0.paneTree.allPaneIds.count }.reduce(0, +) }.reduce(0, +) }
            .removeDuplicates()
            .sink { [weak self] totalPanes in
                self?.maybeShowPaneCloseHint(totalPanes: totalPanes)
            }
            .store(in: &cancellables)

        // Seed codex + claude defaults from on-disk config so the footer
        // shows real model/effort values immediately when an AI pane is
        // detected. The reload timer below picks up changes (e.g. user
        // edits config.toml or runs /effort which persists to
        // settings.json) so a live switch reflects in the footer within
        // a few seconds.
        let resolvedConfigurationDefaultsLoader: @MainActor @Sendable () -> Void =
            configurationDefaultsLoader ?? { Self.reloadConfigDefaults() }
        if loadsConfigurationDefaults {
            resolvedConfigurationDefaultsLoader()
            configReloadTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { _ in
                Task { @MainActor in resolvedConfigurationDefaultsLoader() }
            }
        }

        // Desktop notification on AI task completion when nusto is
        // backgrounded; tap the banner to jump back to the pane.
        if setsUpTaskNotifications {
            taskNotifier.setup()
            taskNotifier.onTap = { [weak self] paneId in
                self?.activateAndFocus(paneId: paneId)
            }
        }
        // Pause / resume GitInfo's safety polling around app activity.
        // The FSEvents watchers stay subscribed (kernel-driven, free
        // when idle) so the chip is fresh the moment the user comes back.
        becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { _ in
            Task { @MainActor in
                GitInfoCoordinator.shared.setAppActive(true)
            }
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willResignActiveNotification,
            object: nil, queue: .main
        ) { _ in
            Task { @MainActor in
                GitInfoCoordinator.shared.setAppActive(false)
            }
        }

        // Plan 2 menu bar / Plan 3 chrome menu post these. queue: .main
        // pins the block to the main thread so assumeIsolated lets us
        // touch @MainActor state without an extra task hop.
        closePaneObserver = NotificationCenter.default.addObserver(
            forName: .nustoClosePane, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      let activeId = self.workspaces.activeId,
                      let ws = self.workspaces.workspaces.first(where: { $0.id == activeId }),
                      let focused = ws.activeTab?.paneTree.focusedPaneId else { return }
                self.closePaneCascading(paneId: focused)
            }
        }
        closeOtherPanesObserver = NotificationCenter.default.addObserver(
            forName: .nustoCloseOtherPanes, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      let activeId = self.workspaces.activeId,
                      let ws = self.workspaces.workspaces.first(where: { $0.id == activeId }),
                      let focused = ws.activeTab?.paneTree.focusedPaneId else { return }
                let others = (ws.activeTab?.paneTree.allPaneIds ?? []).filter { $0 != focused }
                self.closePanesAsBatch(ids: others)
            }
        }
        closeAllPanesObserver = NotificationCenter.default.addObserver(
            forName: .nustoCloseAllPanesInWorkspace, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      let activeId = self.workspaces.activeId,
                      let ws = self.workspaces.workspaces.first(where: { $0.id == activeId })
                else { return }
                self.closePanesAsBatch(ids: ws.activeTab?.paneTree.allPaneIds ?? [])
            }
        }
        // File menu's "New Pane" — splits the focused pane to the right,
        // matching the ⌘T shortcut handler's existing behaviour.
        newPaneObserver = NotificationCenter.default.addObserver(
            forName: .nustoNewPane, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let id = self.workspaces.activeId else { return }
                self.workspaces.splitFocusedRight(in: id)
            }
        }
        // Plan 3 §A.7: ⌘Z undo most recent pane close (single or batch).
        undoClosePaneObserver = NotificationCenter.default.addObserver(
            forName: .nustoUndoClosePane, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.undoLastPaneClose()
            }
        }

        // OSC 9 desktop notifications from ghostty's action dispatcher.
        // Same attention gating as AI task completion, but the title and
        // body are program-supplied rather than synthesized from kind/cwd.
        GhosttyActionDispatcher.shared.notificationSink = { [weak self] paneId, title, body in
            self?.handleDesktopNotification(paneId: paneId, title: title, body: body)
        }
        GhosttyActionDispatcher.shared.openURLSink = { [weak self] url, paneId in
            // Browser panes are feature-gated off: always open externally.
            guard FeatureFlags.browserPane else {
                NSWorkspace.shared.open(url)
                return
            }
            guard let self = self else { return }
            let modifiers = NSEvent.modifierFlags
            if modifiers.contains(.command) {
                NSWorkspace.shared.open(url)
                return
            }
            self.routeURLToBrowserPane(url, sourcePaneId: paneId)
        }
        GhosttyActionDispatcher.shared.mouseShapeSink = { paneId, shape in
            PaneTerminalRegistry.shared.view(for: paneId)?.applyMouseShape(shape)
        }
        // Track the currently hovered URL per pane so plain-click in
        // mouseUp can short-circuit to openURLSink. Ghostty fires this
        // whenever the cursor enters/exits a hyperlinked cell.
        GhosttyActionDispatcher.shared.mouseOverLinkSink = { paneId, url in
            PaneTerminalRegistry.shared.view(for: paneId)?.setCurrentLinkURL(url)
        }
        GhosttyActionDispatcher.shared.childExitedSink = { paneId, exitCode, runtimeMs in
            let state = PaneExitState(
                exitCode: exitCode,
                runtimeMs: runtimeMs,
                finishedAt: Date()
            )
            PaneRuntimeRegistry.shared.setExited(state, for: paneId)
        }
        GhosttyActionDispatcher.shared.startSearchSink = { paneId in
            let s = PaneRuntimeRegistry.shared.searchState(for: paneId)
            s.visible = true
        }
        GhosttyActionDispatcher.shared.endSearchSink = { paneId in
            let s = PaneRuntimeRegistry.shared.searchState(for: paneId)
            s.visible = false
            s.query = ""
            s.resultStatus = .idle
            s.loading = false
        }
        GhosttyActionDispatcher.shared.searchTotalSink = { paneId, total in
            let s = PaneRuntimeRegistry.shared.searchState(for: paneId)
            if total <= 0 {
                s.resultStatus = .noMatch
            } else {
                // Preserve existing current index if we have one; otherwise default
                // to 1 (a SEARCH_SELECTED event will refine this if/when ghostty
                // sends one).
                if case .results(_, let cur) = s.resultStatus {
                    s.resultStatus = .results(total: total, current: min(cur, total))
                } else {
                    s.resultStatus = .results(total: total, current: 1)
                }
            }
            s.loading = false
        }
        GhosttyActionDispatcher.shared.searchSelectedSink = { paneId, selected in
            let s = PaneRuntimeRegistry.shared.searchState(for: paneId)
            guard selected >= 0 else { return }  // -1 = "no current match"
            // ghostty's `selected` is 0-indexed; UI shows 1-indexed.
            if case .results(let total, _) = s.resultStatus {
                s.resultStatus = .results(total: total, current: selected + 1)
            }
        }
        GhosttyActionDispatcher.shared.keyTableSink = { paneId, name in
            // Empty name means deactivated / back to default key table.
            // Any name containing "copy" (case-insensitive) means we're in copy mode.
            let active = name.lowercased().contains("copy")
            PaneRuntimeRegistry.shared.setCopyModeActive(active, for: paneId)
        }
        // OSC 9;4 progress reports → per-pane progress line above the footer.
        // Doesn't capture self: the registry is a singleton.
        GhosttyActionDispatcher.shared.progressSink = { paneId, state, progress in
            let input: PaneProgressState.Input = {
                switch state {
                case GHOSTTY_PROGRESS_STATE_SET:           return .setProgress
                case GHOSTTY_PROGRESS_STATE_REMOVE:        return .removed
                case GHOSTTY_PROGRESS_STATE_ERROR:         return .errored
                case GHOSTTY_PROGRESS_STATE_INDETERMINATE: return .indeterminate
                case GHOSTTY_PROGRESS_STATE_PAUSE:         return .removed // treat pause as no-progress for v1
                default: return .removed
                }
            }()

            // ghostty's `progress` is int8_t; -1 means "no progress reported".
            // Clamp to 0...100 before passing to apply().
            let percent = UInt8(max(0, min(100, Int(progress))))

            var current = PaneRuntimeRegistry.shared.progressState(for: paneId)
            current.apply(state: input, percent: percent)
            PaneRuntimeRegistry.shared.setProgressState(current, for: paneId)

            // 100% running → fade to idle 800ms later. (Setting back to .idle
            // will animate the bar away via .nustoBar.)
            if input == .setProgress && percent >= 100 {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(800))
                    // Only fade if no further updates have arrived in the meantime.
                    let still = PaneRuntimeRegistry.shared.progressState(for: paneId)
                    if still.kind == .running && still.fraction >= 0.999 {
                        PaneRuntimeRegistry.shared.setProgressState(.idle, for: paneId)
                    }
                }
            }
        }
        GhosttyActionDispatcher.shared.secureInputSink = { paneId, enabled in
            if enabled {
                SecureInputCoordinator.shared.acquire(paneId: paneId)
            } else {
                SecureInputCoordinator.shared.release(paneId: paneId)
            }
        }
        // Pane busy→idle policy. Active app + pane unfocused → red dot.
        // Inactive app → desktop notification (no dot, the banner is
        // the surfacing mechanism). Active app + pane focused → ignore;
        // user is already looking.
        PaneAIRegistry.shared.onPaneTaskFinished = { [weak self] paneId in
            guard let self else { return }
            self.handlePaneTaskFinished(paneId: paneId)
        }
        PaneAIRegistry.shared.$aiKindByPaneId
            .sink { [weak self] kinds in
                guard let self else { return }
                let exitedGrokPanes = self.grokSessionByPane.keys.filter {
                    kinds[$0] != .grok
                }
                exitedGrokPanes.forEach(self.releaseGrokPane)
            }
            .store(in: &cancellables)

        // Detect what's running inside each pane's PTY so the sidebar
        // subtitle list and the per-pane AI footer can show live state.
        if startsBackgroundServices {
            paneAIPoller.start()
        }

        // Watch claude transcripts and feed per-pane context inventory
        // stores. The store provider is the same lazy lookup used by
        // PaneFooterBar's CTX popover, so the bar and the popover share
        // the same data.
        self.claudeTranscriptScanner = ClaudeTranscriptScanner(
            storeProvider: { [weak self] paneId in
                self?.contextStore(for: paneId) ?? ContextInventoryStore()
            },
            subagentStoreProvider: { paneId in
                PaneAIRegistry.shared.subagentStore(for: paneId)
            }
        )
        if startsBackgroundServices {
            claudeTranscriptScanner.start()
        }

        // Hook acceleration: claude code SessionStart / Stop / Notification
        // events get bridged through /tmp/nusto-cc-events.jsonl by the
        // installed nusto-claude-hook script. The listener watches that
        // file and kicks the AI poller within ms of an event firing.
        // Idle (and harmless) when the hook isn't installed.
        self.claudeEventListener = NustoClaudeEventListener(poller: paneAIPoller)
        if startsBackgroundServices {
            claudeEventListener.start()
        }

        // Codex rollout transcripts: ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl.
        // Provides per-pane CTX bar / category fill for codex panes the same
        // way ClaudeTranscriptScanner does for claude panes.
        self.codexRolloutScanner = CodexRolloutScanner(
            storeProvider: { [weak self] paneId in
                self?.contextStore(for: paneId) ?? ContextInventoryStore()
            }
        )
        if startsBackgroundServices {
            codexRolloutScanner.start()
        }

        // Kimi wire transcripts: ~/.kimi-code/sessions/wd_*/session_*/
        // agents/main/wire.jsonl. Same role as CodexRolloutScanner for kimi
        // panes — busy edges (turn.prompt / step.end), model + effort, and
        // per-turn context usage for the CTX bar.
        self.kimiWireScanner = KimiWireScanner(
            storeProvider: { [weak self] paneId in
                self?.contextStore(for: paneId) ?? ContextInventoryStore()
            }
        )
        if startsBackgroundServices {
            kimiWireScanner.start()
        }
        isReady = true

        // Start the browser MCP socket server + sidecar file maintenance
        // last so dependencies above (workspaces, registries) are fully
        // wired. Background-services flag also gates this so unit tests
        // don't try to bind a socket.
        if startsBackgroundServices, FeatureFlags.browserPane {
            startBrowserMCP()
        }
    }

    func completeUpdateStartupMaintenance(
        _ outcome: UpdateStartupMaintenanceOutcome
    ) {
        guard startsBackgroundServices, !updateHeartbeatStarted else { return }
        switch outcome {
        case .ready:
            updateHeartbeatStarted = true
            heartbeat.start(settings: settings.remote)
        case .blocked:
            UpdateDiagnosticsLog.event(
                "startup maintenance outcome .blocked; update heartbeat not started"
            )
            update.reportStartupRecoveryBlocked()
        case .skipped:
            break
        }
    }

    deinit {
        // AppModel is created on the main actor and lives there for the
        // app's lifetime, so deinit (when it does run, e.g. in tests)
        // is reached from the main thread. assumeIsolated lets us touch
        // the @MainActor-isolated cleanup state without crossing actors.
        MainActor.assumeIsolated {
            configReloadTimer?.invalidate()
            if let token = becomeActiveObserver {
                NotificationCenter.default.removeObserver(token)
            }
            if let token = resignActiveObserver {
                NotificationCenter.default.removeObserver(token)
            }
            if let token = closePaneObserver {
                NotificationCenter.default.removeObserver(token)
            }
            if let token = closeOtherPanesObserver {
                NotificationCenter.default.removeObserver(token)
            }
            if let token = closeAllPanesObserver {
                NotificationCenter.default.removeObserver(token)
            }
            if let token = newPaneObserver {
                NotificationCenter.default.removeObserver(token)
            }
            if let token = undoClosePaneObserver {
                NotificationCenter.default.removeObserver(token)
            }
        }
    }

    /// Bring up the BrowserSocketServer + dispatcher, and start mirroring
    /// `PaneAIRegistry.aiKindByPaneId` into per-pane sidecar files at
    /// `~/Library/Application Support/nusto/<pid>/session-<paneid>` so
    /// `nusto-mcp` can pick up the agent session id even when the AI
    /// was started after the shell was spawned (env vars are immutable
    /// post-fork).
    func startBrowserMCP() {
        let dispatcher = BrowserVerbDispatcher(
            registry: BrowserRegistry.shared,
            workspaceController: workspaces,
            aiRegistry: PaneAIRegistry.shared
        )
        browserDispatcher = dispatcher

        // Decode JSON-RPC frame, dispatch, encode result. Errors during
        // decode are turned into a JSON-RPC parse-error response so the
        // peer always gets a framed reply (never a silent drop).
        // BrowserVerbDispatcher is a @MainActor struct, so we can't
        // capture it weakly — capture self weakly instead and read the
        // current dispatcher off the main actor inside the handler.
        browserSocketServer.handler = { @Sendable [weak self] requestData in
            do {
                let request = try JSONDecoder().decode(JSONRPCRequest.self, from: requestData)
                // The MCP binary embeds NUSTO_AGENT_SESSION_ID into every
                // request as `_session_id`. v1 falls back to `_terminal_id`
                // for shells that aren't AI sessions yet — pane id and
                // session id are the same UUID anyway.
                let raw = (request.params?["_session_id"]?.value as? String)
                    ?? (request.params?["_terminal_id"]?.value as? String)
                let resolvedSessionId = raw.flatMap(UUID.init)
                guard let dispatcher = await MainActor.run(body: { [weak self] in self?.browserDispatcher }) else {
                    let err = JSONRPCResponse(
                        id: request.id, result: nil,
                        error: JSONRPCError(code: -32603, message: "dispatcher not ready")
                    )
                    return (try? JSONEncoder().encode(err)) ?? Data()
                }
                let response = await dispatcher.dispatch(
                    method: request.method,
                    params: request.params,
                    id: request.id,
                    callerSessionId: resolvedSessionId
                )
                return (try? JSONEncoder().encode(response)) ?? Data()
            } catch {
                let err = JSONRPCResponse(
                    id: nil, result: nil,
                    error: JSONRPCError(code: -32700, message: "parse error: \(error)")
                )
                return (try? JSONEncoder().encode(err)) ?? Data()
            }
        }

        do {
            try browserSocketServer.start()
        } catch {
            // Socket bind failure isn't fatal — the rest of the app still
            // works, just without MCP. nusto-mcp will fail to connect and
            // surface that to the user. Log via NSLog so the reason is
            // visible in Console.app.
            NSLog("nusto: BrowserSocketServer.start failed: \(error)")
        }

        // Mirror current AI session state into sidecar files, then keep
        // them in sync as the registry's classification changes.
        syncAgentSessionSidecars(for: PaneAIRegistry.shared.aiKindByPaneId.keys.compactMap { $0 })
        PaneAIRegistry.shared.$aiKindByPaneId
            .receive(on: DispatchQueue.main)
            .sink { [weak self] kinds in
                guard let self else { return }
                self.syncAgentSessionSidecars(for: Array(kinds.keys))
            }
            .store(in: &cancellables)
    }

    /// Tear down the socket server. Safe to call multiple times. Hooked
    /// from `applicationWillTerminate`; the listener also closes on
    /// process exit, but explicit shutdown removes the pid directory
    /// (and any sidecar files inside) so a relaunch starts clean.
    func stopBrowserMCP() {
        browserSocketServer.stop()
        browserDispatcher = nil
        sidecarPanesWritten.removeAll()
    }

    /// Diff `wantedPaneIds` against `sidecarPanesWritten` and align the
    /// on-disk session-<paneid> files. Each AI-detected pane gets its
    /// own file containing the session id (= pane id in v1); panes whose
    /// AI classification cleared get their file removed.
    private func syncAgentSessionSidecars(for wantedPaneIds: [UUID]) {
        let registry = PaneAIRegistry.shared
        let dir = BrowserSocketServer.runtimeDirectory()
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let liveSessions = Set(wantedPaneIds.compactMap { paneId -> UUID? in
            registry.aiSessionId(for: paneId)
        })
        // Add or refresh files for newly-detected sessions.
        for paneId in liveSessions where !sidecarPanesWritten.contains(paneId) {
            let url = dir.appendingPathComponent("session-\(paneId.uuidString)")
            try? paneId.uuidString.data(using: .utf8)?.write(to: url, options: .atomic)
            sidecarPanesWritten.insert(paneId)
        }
        // Remove stale files for panes that no longer have an AI session.
        for paneId in sidecarPanesWritten where !liveSessions.contains(paneId) {
            let url = dir.appendingPathComponent("session-\(paneId.uuidString)")
            try? FileManager.default.removeItem(at: url)
            sidecarPanesWritten.remove(paneId)
        }
    }

    /// Reloads the on-disk codex/claude/kimi default model + effort into the
    /// shared `PaneAIRegistry`. Called once at init, then every 5s by the
    /// reload timer. Static so the timer closure doesn't have to weakly
    /// retain `self`; the registry is a singleton.
    private static func reloadConfigDefaults() {
        let codex = CodexConfigReader.load()
        let registry = PaneAIRegistry.shared
        if registry.codexDefaultModel != codex.model {
            registry.codexDefaultModel = codex.model
        }
        if registry.codexDefaultEffort != codex.reasoningEffort {
            registry.codexDefaultEffort = codex.reasoningEffort
        }
        let claudeEffort = ClaudeConfigReader.load().effortLevel
        if registry.claudeDefaultEffort != claudeEffort {
            registry.claudeDefaultEffort = claudeEffort
        }
        let kimi = KimiConfigReader.load()
        if registry.kimiDefaultModel != kimi.model {
            registry.kimiDefaultModel = kimi.model
        }
        if registry.kimiDefaultEffort != kimi.effort {
            registry.kimiDefaultEffort = kimi.effort
        }
        if registry.kimiModelOptions != kimi.models {
            registry.kimiModelOptions = kimi.models
        }
    }

    private func handlePaneTaskFinished(paneId: UUID) {
        let registry = PaneAIRegistry.shared
        let decision = AttentionDecision.compute(
            isAppActive: NSApp.isActive,
            paneIsVisible: paneIsVisible(paneId)
        )
        if decision.setRedDot {
            registry.setAttention(paneId)
        }
        if decision.postNotification {
            guard let kind = registry.aiKindByPaneId[paneId] else { return }
            let cwd = registry.aiCwdByPaneId[paneId]
            taskNotifier.post(paneId: paneId, kind: kind, cwd: cwd)
        }
    }

    /// OSC 9 entry point. ghostty's action callback funnels here via the
    /// dispatcher's `notificationSink`. Same gating as `handlePaneTaskFinished`,
    /// but title/body come from the OSC payload (program-supplied) instead of
    /// the AI-kind/cwd convention.
    func handleDesktopNotification(paneId: UUID, title: String, body: String) {
        if captureGrokCompletionOSC(paneId: paneId, title: title, body: body) {
            return
        }
        let registry = PaneAIRegistry.shared
        let decision = AttentionDecision.compute(
            isAppActive: NSApp.isActive,
            paneIsVisible: paneIsVisible(paneId)
        )
        if decision.setRedDot {
            registry.setAttention(paneId)
        }
        if decision.postNotification {
            let kind = registry.aiKindByPaneId[paneId]
            let resolvedTitle = title.isEmpty ? nil : title
            let resolvedBody = body.isEmpty ? nil : body
            taskNotifier.post(
                paneId: paneId,
                kind: kind,
                cwd: nil,
                titleOverride: resolvedTitle,
                bodyOverride: resolvedBody
            )
        }
    }

    // MARK: - Grok Build integration

    private func resolveGrokHome(from quota: SettingsModel.Quota) {
        do {
            let resolved = try GrokHomeResolver.resolve(
                override: quota.grokHomeOverride
            )
            if let current = grokHomeSelection,
               current.url == resolved.url,
               current.source == resolved.source,
               current.identity == resolved.identity {
                grokHomeDiagnostic = nil
                return
            }
            grokHomeSelection = resolved
            grokHomeDiagnostic = nil
        } catch {
            grokHomeSelection = nil
            grokHomeDiagnostic =
                (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
    }

    private func applyGrokConfiguration(_ quota: SettingsModel.Quota) {
        resolveGrokHome(from: quota)
        guard startsBackgroundServices else {
            grokBillingState = .disabled
            return
        }
        configureGrokTracking(
            enabled: quota.trackGrokStatus,
            home: grokHomeSelection
        )
        configureGrokBilling(
            enabled: quota.readGrokAccountUsage,
            home: grokHomeSelection
        )
    }

    private func configureGrokTracking(
        enabled: Bool,
        home: GrokHomeSelection?
    ) {
        let generation = enabled ? home?.generation : nil
        if appliedGrokTrackingEnabled == enabled,
           appliedGrokTrackingGeneration == generation,
           grokTrackingState == .active {
            return
        }

        guard enabled else {
            stopGrokTracking(removeManagedHook: true)
            grokTrackingState = .disabled
            appliedGrokTrackingEnabled = false
            appliedGrokTrackingGeneration = nil
            return
        }
        guard let home else {
            // An invalid replacement cannot keep writing metadata into the
            // old generation after readers have stopped. Remove only the
            // Nusto-owned hook; foreign Grok hooks are never touched.
            stopGrokTracking(removeManagedHook: true)
            grokTrackingState = .invalidHome
            appliedGrokTrackingEnabled = false
            appliedGrokTrackingGeneration = nil
            return
        }

        stopGrokTracking(removeManagedHook: true)
        grokTrackingState = .installing
        let installer = grokHookInstallerFactory(home)
        grokHookInstaller = installer
        do {
            try installer.install()
            let listener = GrokHookEventListener(
                eventURL: installer.eventURL,
                homeGeneration: home.generation,
                // This generation's event file does not exist before install,
                // so every record is live. Skipping the first poll would lose
                // a prompt written between hook installation and listener
                // startup, preventing its durable update tailer from starting.
                skipExisting: false
            )
            grokHookListener = listener
            Task {
                await listener.start { [weak self] event in
                    self?.handleGrokHookEvent(event)
                }
            }
            grokTrackingState = .active
            appliedGrokTrackingEnabled = true
            appliedGrokTrackingGeneration = home.generation
        } catch {
            grokTrackingState = .failed(error.localizedDescription)
            // A failed install is not an applied configuration. The next
            // settings publication retries this same home instead of silently
            // treating the broken hook as active.
            appliedGrokTrackingEnabled = false
            appliedGrokTrackingGeneration = nil
        }
    }

    #if DEBUG
    func _testConfigureGrokTracking(
        enabled: Bool,
        home: GrokHomeSelection?
    ) {
        configureGrokTracking(enabled: enabled, home: home)
    }
    #endif

    private func stopGrokTracking(removeManagedHook: Bool) {
        if let listener = grokHookListener {
            Task { await listener.stop() }
        }
        grokHookListener = nil
        grokUpdateTasks.values.forEach { $0.cancel() }
        grokUpdateTasks.removeAll()
        for paneID in grokSessionByPane.keys {
            PaneAIRegistry.shared.clearGrokLifecycle(for: paneID)
        }
        grokLifecycleStore = GrokLifecycleStore()
        grokPaneBySession.removeAll()
        grokSessionByPane.removeAll()
        grokCompletionGraceTasks.values.forEach { $0.cancel() }
        grokCompletionGraceTasks.removeAll()
        grokCompletionCoordinator = GrokCompletionCoordinator()
        grokCompletionKeysByPane.removeAll()
        grokCompletionShouldNotify.removeAll()
        pendingGrokOSCCandidatesByPane.removeAll()
        if removeManagedHook, let installer = grokHookInstaller {
            try? installer.uninstall()
            grokHookInstaller = nil
        }
        appliedGrokTrackingEnabled = false
        appliedGrokTrackingGeneration = nil
    }

    /// Stop all Grok-owned background work and remove only the hook/runtime
    /// files installed by this process. Called during normal app termination;
    /// crash recovery is handled by the next installer generation.
    func shutdownGrokIntegration() {
        grokBillingRefreshTask?.cancel()
        grokBillingRefreshTask = nil
        let controller = grokBillingController
        let billingStopped = DispatchSemaphore(value: 0)
        Task.detached {
            await controller.cancel()
            billingStopped.signal()
        }
        // The probe's cancellation path polls for at most 100 ms and gives
        // its private process group 250 ms to exit before SIGKILL.
        _ = billingStopped.wait(timeout: .now() + 1)
        stopGrokTracking(removeManagedHook: true)
    }

    private func configureGrokBilling(
        enabled: Bool,
        home: GrokHomeSelection?
    ) {
        let generation = enabled ? home?.generation : nil
        if appliedGrokBillingEnabled == enabled,
           appliedGrokBillingGeneration == generation {
            return
        }
        grokBillingRefreshTask?.cancel()
        appliedGrokBillingEnabled = enabled
        appliedGrokBillingGeneration = generation
        if !enabled {
            grokBillingState = .disabled
        } else if home == nil {
            grokBillingState = .unavailable
        } else {
            grokBillingState = .loading
        }
        publishCurrentQuotaToRemote()

        let controller = grokBillingController
        grokBillingRefreshTask = Task { @MainActor [weak self] in
            await controller.configure(enabled: enabled, home: home)
            guard let self, !Task.isCancelled else { return }
            if !enabled || home == nil {
                let state = await controller.currentState()
                self.acceptGrokBillingState(
                    state,
                    enabled: enabled,
                    generation: generation
                )
                return
            }

            var force = true
            while !Task.isCancelled {
                let state = await controller.refresh(force: force)
                guard !Task.isCancelled else { return }
                self.acceptGrokBillingState(
                    state,
                    enabled: enabled,
                    generation: generation
                )
                force = false
                do {
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                } catch {
                    return
                }
            }
        }
    }

    private func acceptGrokBillingState(
        _ state: GrokBillingLoadState,
        enabled: Bool,
        generation: UUID?
    ) {
        guard appliedGrokBillingEnabled == enabled,
              appliedGrokBillingGeneration == generation
        else { return }
        grokBillingState = state
        publishCurrentQuotaToRemote()
    }

    private func publishCurrentQuotaToRemote() {
        remoteStorage?.updateQuota(
            snapshot: quotaPoller.snapshot,
            status: quotaPoller.status,
            freshness: quotaPoller.freshness,
            grokState: grokBillingState
        )
    }

    private func handleGrokHookEvent(_ event: GrokHookEvent) {
        guard event.homeGeneration == grokHomeSelection?.generation else {
            return
        }
        if event.name == .userPromptSubmit {
            startGrokUpdatesTask(
                for: event.sessionID,
                replaySince: event.replayBoundary
            )
        }

        let ttyPaneID = event.tty.flatMap(paneIDForTTY)
        let paneID = ttyPaneID ?? grokPaneBySession[event.sessionID]
        if let paneID {
            if let previousSession = grokSessionByPane[paneID],
               previousSession != event.sessionID {
                releaseGrokSession(previousSession)
            }
            grokPaneBySession[event.sessionID] = paneID
            grokSessionByPane[paneID] = event.sessionID
        }

        let effect = grokLifecycleStore.apply(event)
        switch effect {
        case .unchanged:
            break
        case .cleared(let sessionID):
            releaseGrokSession(sessionID)
        case .turnCompleted:
            break
        case .changed(let snapshot):
            guard let paneID = paneID ?? grokPaneBySession[snapshot.sessionID] else {
                return
            }
            PaneAIRegistry.shared.setGrokPhase(snapshot.phase, for: paneID)
            if event.name == .userPromptSubmit {
                prepareGrokCompletionTurn(
                    paneID: paneID,
                    sessionID: snapshot.sessionID,
                    promptID: snapshot.activePromptID,
                    turnGeneration: snapshot.turnGeneration
                )
            }
            if event.name == .notification, let attention = snapshot.attention {
                handleGrokAttention(attention, paneID: paneID)
            } else if event.name == .stopFailure {
                cancelGrokCompletion(for: paneID)
                handleGrokAttention(.agentError, paneID: paneID)
            }
        }
    }

    private func startGrokUpdatesTask(
        for sessionID: GrokExternalSessionID,
        replaySince: Date?
    ) {
        guard grokUpdateTasks[sessionID] == nil,
              let home = grokHomeSelection
        else { return }

        grokUpdateTasks[sessionID] = Task { @MainActor [weak self] in
            var tailer: GrokSessionUpdatesTailer?
            while !Task.isCancelled {
                guard let self,
                      self.grokHomeSelection?.generation == home.generation
                else { return }
                if tailer == nil,
                   let updatesURL = try? GrokSessionUpdatesLocator.locate(
                       home: home,
                       sessionID: sessionID
                   ) {
                    tailer = GrokSessionUpdatesTailer(
                        updatesURL: updatesURL,
                        homeGeneration: home.generation,
                        home: home,
                        replaySince: replaySince
                    )
                }
                if let tailer,
                   let updates = try? await tailer.readAvailableCompletions() {
                    for update in updates {
                        self.handleGrokSessionUpdate(update)
                    }
                }
                do {
                    try await Task.sleep(nanoseconds: 150_000_000)
                } catch {
                    return
                }
            }
        }
    }

    private func handleGrokSessionUpdate(_ update: GrokSessionUpdate) {
        guard update.homeGeneration == grokHomeSelection?.generation,
              let paneID = grokPaneBySession[update.sessionID]
        else { return }
        guard case .turnCompleted(let completion) = grokLifecycleStore.apply(update) else {
            return
        }
        PaneAIRegistry.shared.setGrokPhase(completion.snapshot.phase, for: paneID)
        guard update.stopReason == "end_turn" else {
            // Cancellation, refusal and max-turn terminals make the pane idle
            // but are not successful task completions.
            cancelGrokCompletion(for: paneID)
            return
        }
        handleGrokTurnCompleted(
            paneID: paneID,
            sessionID: update.sessionID,
            promptID: completion.promptID,
            turnGeneration: completion.turnGeneration
        )
    }

    private func prepareGrokCompletionTurn(
        paneID: UUID,
        sessionID: GrokExternalSessionID,
        promptID: GrokPromptID?,
        turnGeneration: UInt64
    ) {
        pendingGrokOSCCandidatesByPane.removeValue(forKey: paneID)
        guard let promptID else {
            cancelGrokCompletion(for: paneID)
            return
        }
        let key = GrokCompletionCorrelationKey(
            paneID: paneID,
            sessionID: sessionID,
            promptID: promptID,
            turnGeneration: turnGeneration
        )
        grokCompletionKeysByPane[paneID] = key
        grokCompletionShouldNotify = grokCompletionShouldNotify.filter {
            $0.key.paneID != paneID
        }
        applyGrokCompletionEffect(grokCompletionCoordinator.beginTurn(key))
    }

    private func handleGrokTurnCompleted(
        paneID: UUID,
        sessionID: GrokExternalSessionID,
        promptID: GrokPromptID,
        turnGeneration: UInt64
    ) {
        let key = GrokCompletionCorrelationKey(
            paneID: paneID,
            sessionID: sessionID,
            promptID: promptID,
            turnGeneration: turnGeneration
        )
        let pending = pendingGrokOSCCandidatesByPane.removeValue(forKey: paneID)
        if grokCompletionKeysByPane[paneID] != key {
            prepareGrokCompletionTurn(
                paneID: paneID,
                sessionID: sessionID,
                promptID: promptID,
                turnGeneration: turnGeneration
            )
        }

        if let pending,
           pending.sessionID == sessionID,
           pending.turnGeneration == turnGeneration {
            applyGrokCompletionEffect(
                grokCompletionCoordinator.observeOSCCompletion(
                    pending.candidate,
                    for: key,
                    phase: .finishing,
                    observedAt: pending.observedAt
                )
            )
        }

        let decision = AttentionDecision.compute(
            isAppActive: NSApp.isActive,
            paneIsVisible: paneIsVisible(paneID)
        )
        if decision.setRedDot {
            PaneAIRegistry.shared.setAttention(paneID)
        }
        grokCompletionShouldNotify[key] = decision.postNotification
        applyGrokCompletionEffect(
            grokCompletionCoordinator.observeDurableTurnCompleted(
                for: key,
                observedAt: Date()
            )
        )
    }

    private func captureGrokCompletionOSC(
        paneId: UUID,
        title: String,
        body: String
    ) -> Bool {
        guard PaneAIRegistry.shared.aiKindByPaneId[paneId] == .grok,
              let sessionID = grokSessionByPane[paneId],
              let snapshot = grokLifecycleStore.snapshots[sessionID],
              snapshot.attention == nil
        else { return false }

        let candidate = GrokOSCCompletionCandidate(title: title, body: body)
        let observedAt = Date()
        let phase: GrokTurnPhase
        if snapshot.phase == .busy {
            phase = .busy
        } else if snapshot.phase == .finishing {
            phase = .finishing
        } else if snapshot.phase == .idle,
                  grokCompletionGraceTasks[paneId] != nil {
            // The semantic turn is already idle; `.finishing` here tells the
            // pure coordinator this OSC may still belong to its 350 ms
            // wording grace. The coordinator checks the exact deadline.
            phase = .finishing
        } else {
            return false
        }

        guard let key = grokCompletionKeysByPane[paneId],
              key.sessionID == sessionID,
              key.turnGeneration == snapshot.turnGeneration
        else {
            guard phase == .finishing else { return false }
            pendingGrokOSCCandidatesByPane[paneId] = PendingGrokOSCCandidate(
                sessionID: sessionID,
                turnGeneration: snapshot.turnGeneration,
                candidate: candidate,
                observedAt: observedAt
            )
            return true
        }
        applyGrokCompletionEffect(
            grokCompletionCoordinator.observeOSCCompletion(
                candidate,
                for: key,
                phase: phase,
                observedAt: observedAt
            )
        )
        return true
    }

    private func applyGrokCompletionEffect(
        _ effect: GrokCompletionCoordinationEffect
    ) {
        switch effect {
        case .none:
            break
        case .cancelFallback(let key):
            grokCompletionGraceTasks.removeValue(forKey: key.paneID)?.cancel()
            grokCompletionShouldNotify.removeValue(forKey: key)
        case .cancelFallbackAndEmitNative(let key, let candidate):
            grokCompletionGraceTasks.removeValue(forKey: key.paneID)?.cancel()
            if grokCompletionShouldNotify.removeValue(forKey: key) == true {
                taskNotifier.post(
                    paneId: key.paneID,
                    kind: .grok,
                    cwd: nil,
                    titleOverride: candidate.title.isEmpty ? nil : candidate.title,
                    bodyOverride: candidate.body.isEmpty ? nil : candidate.body,
                    identifierSuffix: "grok-completion-\(key.turnGeneration)"
                )
            }
        case .scheduleFallback(let key, let deadline):
            grokCompletionGraceTasks.removeValue(forKey: key.paneID)?.cancel()
            let delay = max(0, deadline.timeIntervalSinceNow)
            grokCompletionGraceTasks[key.paneID] = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(
                        nanoseconds: UInt64(delay * 1_000_000_000)
                    )
                } catch {
                    return
                }
                guard let self else { return }
                self.applyGrokCompletionEffect(
                    self.grokCompletionCoordinator.fallbackDeadlineReached(
                        for: key,
                        at: Date()
                    )
                )
            }
        case .emitFallback(let key):
            grokCompletionGraceTasks.removeValue(forKey: key.paneID)
            if grokCompletionShouldNotify.removeValue(forKey: key) == true {
                taskNotifier.post(
                    paneId: key.paneID,
                    kind: .grok,
                    cwd: PaneAIRegistry.shared.cwd(forPaneId: key.paneID),
                    identifierSuffix: "grok-completion-\(key.turnGeneration)"
                )
            }
        }
    }

    private func cancelGrokCompletion(for paneID: UUID) {
        applyGrokCompletionEffect(grokCompletionCoordinator.cancelPane(paneID))
        grokCompletionGraceTasks.removeValue(forKey: paneID)?.cancel()
        if let key = grokCompletionKeysByPane.removeValue(forKey: paneID) {
            grokCompletionShouldNotify.removeValue(forKey: key)
        }
        grokCompletionShouldNotify = grokCompletionShouldNotify.filter {
            $0.key.paneID != paneID
        }
        pendingGrokOSCCandidatesByPane.removeValue(forKey: paneID)
    }

    private func handleGrokAttention(
        _ attention: GrokAttentionKind,
        paneID: UUID
    ) {
        let decision = AttentionDecision.compute(
            isAppActive: NSApp.isActive,
            paneIsVisible: paneIsVisible(paneID)
        )
        if decision.setRedDot {
            PaneAIRegistry.shared.setAttention(paneID)
        }
        guard decision.postNotification else { return }
        let suffix: String
        switch attention {
        case .permissionPrompt:
            suffix = "grok-permission"
        case .agentError:
            suffix = "grok-error"
        }
        let copy = GrokAttentionNotificationCopy.content(for: attention)
        taskNotifier.post(
            paneId: paneID,
            kind: .grok,
            cwd: nil,
            titleOverride: copy.title,
            bodyOverride: copy.body,
            identifierSuffix: suffix
        )
    }

    private func paneIDForTTY(_ tty: String) -> UUID? {
        let registry = PaneTerminalRegistry.shared
        return registry.paneIds.first {
            registry.view(for: $0)?.ttyName == tty
        }
    }

    private func releaseGrokPane(_ paneID: UUID) {
        if let sessionID = grokSessionByPane[paneID] {
            releaseGrokSession(sessionID)
        } else {
            cancelGrokCompletion(for: paneID)
        }
    }

    private func releaseGrokSession(_ sessionID: GrokExternalSessionID) {
        grokUpdateTasks.removeValue(forKey: sessionID)?.cancel()
        for effect in grokCompletionCoordinator.cancelSession(sessionID) {
            applyGrokCompletionEffect(effect)
        }
        if let paneID = grokPaneBySession.removeValue(forKey: sessionID) {
            grokSessionByPane.removeValue(forKey: paneID)
            PaneAIRegistry.shared.clearGrokLifecycle(for: paneID)
            cancelGrokCompletion(for: paneID)
        }
        grokLifecycleStore.removeSession(sessionID)
    }

    /// Route a URL clicked in a terminal pane to a browser pane in the same
    /// workspace. Smart-reuse: if there's an unbonded (`.free`) browser pane
    /// already open in the workspace, navigate it to the new URL. Otherwise
    /// spawn a new free browser pane to the right of the source pane.
    /// Wired in by the `openURLSink` above; ⌘+click is intercepted there
    /// and routes to the system browser instead.
    func routeURLToBrowserPane(_ url: URL, sourcePaneId: UUID) {
        guard let ws = workspaces.workspaces.first(where: {
            $0.tabs.contains(where: { $0.paneTree.allPaneIds.contains(sourcePaneId) })
        }) else { return }

        // Find an existing unbonded (`.free`) browser pane in this workspace,
        // flattening across all tabs (not just the active one).
        var unbondedId: UUID?
        for tab in ws.tabs {
            Self.walkLeaves(in: tab.paneTree.root) { pane in
                guard unbondedId == nil,
                      pane.kind == .browser,
                      pane.browser?.owner == .free
                else { return }
                unbondedId = pane.id
            }
            if unbondedId != nil { break }
        }

        if let unbondedId = unbondedId {
            // Reuse: navigate the existing pane.
            if let webView = BrowserRegistry.shared.webView(for: unbondedId) {
                webView.load(URLRequest(url: url))
            }
            // Persist the URL so a refresh / reopen restores correctly.
            workspaces.updatePaneBrowserURL(paneId: unbondedId, url: url.absoluteString)
            return
        }

        // No reusable pane → spawn one to the right of the source pane.
        workspaces.spawnBrowserPane(near: sourcePaneId, url: url.absoluteString, owner: .free)
    }

    /// Walks every leaf pane in `node` in tree order. Mirrors the private
    /// `WorkspaceController.walkLeaves` so AppModel can read pane state
    /// without going through `allPaneIds` + per-id lookups.
    private static func walkLeaves(in node: PaneNode, _ visit: (Pane) -> Void) {
        switch node {
        case .leaf(let p): visit(p)
        case .split(_, _, _, let l, let r):
            walkLeaves(in: l, visit)
            walkLeaves(in: r, visit)
        }
    }

    /// Restart the child process in this pane in place. Clears the exited
    /// state, bumps the runtime registry's restart token (which forces
    /// PaneTreeView's leaf identity to change → SwiftUI rebuilds →
    /// TerminalPane.makeNSView spawns a fresh GhosttyTerminalView and
    /// surface), and disposes the cached view so makeNSView's cache check
    /// sees nothing and builds new.
    func restartPane(paneId: UUID) {
        PaneTerminalRegistry.shared.dispose(paneId: paneId)
        // dispose() already calls PaneRuntimeRegistry.clearAll which removes
        // exited state. Bump the token AFTER clearAll so subscribers see the
        // new identity, not the old one with stale state.
        PaneRuntimeRegistry.shared.bumpRestartToken(for: paneId)
    }

    /// Close a non-focused pane by id. Walks workspaces to find the owning
    /// one, focuses the pane there (so the existing closeFocusedPane path
    /// works), then closes.
    @discardableResult
    func closePane(paneId: UUID) -> UUID? {
        guard let ws = workspaces.workspaces.first(where: { ws in
            ws.tabs.contains(where: { $0.paneTree.allPaneIds.contains(paneId) })
        }) else { return nil }
        workspaces.focusPane(paneId, in: ws.id)
        return closeFocusedPane(in: ws.id)
    }

    /// User-initiated close that respects the terminal ↔ browser bond:
    /// closing an agent terminal also closes any browser pane owned by
    /// `.agent(thatTerminalPaneId)`. If a bonded browser has navigated
    /// past its blank initial URL we surface an `NSAlert` first; the
    /// user can cancel and nothing closes. Browser-pane closes don't
    /// cascade in reverse — releasing ownership is enough.
    ///
    /// Plan 3 §A.7: instead of immediately killing PTYs, captures a
    /// snapshot and detaches the leaf from the tree. The
    /// `paneUndoBuffer` holds the snapshot for 5s; either Undo restores
    /// it, or the buffer finalizes (kills the quarantined PTYs).
    ///
    /// Plan A: a tab left empty by the close auto-closes too when the
    /// workspace still has other tabs (`autoCloseEmptiedTabs`); undo
    /// then recreates the tab.
    ///
    /// Returns `true` if the close went through, `false` if the user
    /// cancelled at the confirm prompt or the pane couldn't be located.
    @discardableResult
    func closePaneCascading(paneId: UUID) -> Bool {
        guard let ws = workspaces.workspaces.first(where: { ws in
            ws.tabs.contains(where: { $0.paneTree.allPaneIds.contains(paneId) })
        }) else { return false }
        // Search every tab (not just the active one) so a pane living in
        // a background tab closes through the same machinery — matching
        // `capturePaneSnapshot`'s contract.
        guard let pane = paneInWorkspace(ws, id: paneId) else { return false }

        // Plan 3 §A.8: confirm before killing a streaming AI session.
        // Idle AI panes and plain shells close without prompt.
        if PaneAIRegistry.shared.isStreaming(paneId) {
            let alert = NSAlert()
            alert.messageText = String(localized: "pane.close.confirm.title")
            alert.informativeText = String(localized: "pane.close.confirm.body")
            alert.addButton(withTitle: String(localized: "pane.close.confirm.proceed"))
            alert.addButton(withTitle: String(localized: "pane.close.confirm.cancel"))
            if alert.runModal() != .alertFirstButtonReturn { return false }
        }

        var idsToClose: [UUID] = []
        if pane.kind == .terminal {
            let bondedIds = workspaces.bondedBrowserIds(forTerminalPane: paneId)
            if !bondedIds.isEmpty {
                if workspaces.shouldConfirmCascadeClose(forTerminalPane: paneId) {
                    let alert = NSAlert()
                    alert.messageText = String(localized: "appModel.closeBrowser.title")
                    alert.informativeText = String(localized: "appModel.closeBrowser.body")
                    alert.addButton(withTitle: String(localized: "common.close"))
                    alert.addButton(withTitle: String(localized: "common.cancel"))
                    let response = alert.runModal()
                    if response != .alertFirstButtonReturn { return false }
                }
                idsToClose.append(contentsOf: bondedIds)
            }
        }
        idsToClose.append(paneId)

        var snapshots: [PaneUndoSnapshot] = []
        for id in idsToClose {
            if let snap = capturePaneSnapshot(paneId: id) {
                snapshots.append(snap)
                workspaces.detachPaneFromTree(paneId: id, in: snap.workspaceId)
            }
        }
        autoCloseEmptiedTabs(for: &snapshots)
        if snapshots.count == 1 {
            paneUndoBuffer.captureSingle(snapshots[0])
        } else if snapshots.count > 1 {
            paneUndoBuffer.captureBatch(snapshots)
        }
        if !snapshots.isEmpty {
            showUndoCloseToast(count: snapshots.count)
        }
        return !snapshots.isEmpty
    }

    /// Plan 3 §A.7: arm the bottom toast for 5s with a decrementing
    /// seconds counter. Calling again replaces the timer (matches the
    /// PaneUndoBuffer's "single-slot" semantics — a second close
    /// finalizes the previous quarantine).
    func showUndoCloseToast(count: Int) {
        undoCloseTimerTask?.cancel()
        undoCloseCount = count
        undoCloseSecondsRemaining = Int(PaneUndoBuffer.quarantineDuration)
        undoCloseToastVisible = true
        undoCloseTimerTask = Task { @MainActor [weak self] in
            for _ in 0..<Int(PaneUndoBuffer.quarantineDuration) {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                guard let self else { return }
                self.undoCloseSecondsRemaining -= 1
                if self.undoCloseSecondsRemaining <= 0 {
                    self.undoCloseToastVisible = false
                    return
                }
            }
            self?.undoCloseToastVisible = false
        }
    }

    private func dismissUndoCloseToast() {
        undoCloseTimerTask?.cancel()
        undoCloseTimerTask = nil
        undoCloseToastVisible = false
    }

    /// Plan 3 §A.8: close many panes under a single Undo slot. Each
    /// pane's bonded browser still cascades down with it; all snapshots
    /// land in one `captureBatch` so `undoLastPaneClose` restores them
    /// together. The 5s window applies to the batch as a whole.
    func closePanesAsBatch(ids: [UUID]) {
        // Plan 3 §A.8: surface ONE summary alert when any pane in the
        // batch is mid-stream — wrapping each pane in its own confirm
        // is annoying. Idle batches close with no prompt.
        let streamingCount = ids.filter { PaneAIRegistry.shared.isStreaming($0) }.count
        if streamingCount > 0 {
            let alert = NSAlert()
            alert.messageText = String(localized: "pane.close.confirm.batch.title")
            alert.informativeText = String(
                format: String(localized: "pane.close.confirm.batch.body"),
                streamingCount
            )
            alert.addButton(withTitle: String(localized: "pane.close.confirm.proceed"))
            alert.addButton(withTitle: String(localized: "pane.close.confirm.cancel"))
            if alert.runModal() != .alertFirstButtonReturn { return }
        }

        var snapshots: [PaneUndoSnapshot] = []
        var seen: Set<UUID> = []
        for id in ids {
            // Capture the cascade list (this pane + any bonded browsers
            // for terminal panes) and detach them all without per-call
            // single-snapshot captures.
            guard let ws = workspaces.workspaces.first(where: { $0.tabs.contains(where: { $0.paneTree.allPaneIds.contains(id) }) }),
                  let pane = paneInWorkspace(ws, id: id) else { continue }
            var idsToClose: [UUID] = []
            if pane.kind == .terminal {
                idsToClose.append(contentsOf:
                    workspaces.bondedBrowserIds(forTerminalPane: id).filter { !seen.contains($0) })
            }
            idsToClose.append(id)
            for closingId in idsToClose where !seen.contains(closingId) {
                seen.insert(closingId)
                if let snap = capturePaneSnapshot(paneId: closingId) {
                    snapshots.append(snap)
                    workspaces.detachPaneFromTree(paneId: closingId, in: snap.workspaceId)
                }
            }
        }
        if snapshots.isEmpty { return }
        autoCloseEmptiedTabs(for: &snapshots)
        if snapshots.count == 1 {
            paneUndoBuffer.captureSingle(snapshots[0])
        } else {
            paneUndoBuffer.captureBatch(snapshots)
        }
        showUndoCloseToast(count: snapshots.count)
    }

    /// Plan 3 §A.7: pop the most-recent close from `paneUndoBuffer` and
    /// restore the leaves to their captured tree positions. Surfaces are
    /// still alive in `PaneTerminalRegistry` (the buffer's quarantine
    /// kept them); the running CLI continues uninterrupted.
    /// Batch restores are applied in reverse so each splice point still
    /// matches its sibling fingerprint.
    func undoLastPaneClose() {
        guard let slot = paneUndoBuffer.popForRestore() else { return }
        switch slot {
        case .single(let snap):
            workspaces.restorePane(snap)
        case .batch(let snaps):
            for snap in snaps.reversed() {
                workspaces.restorePane(snap)
            }
        }
        dismissUndoCloseToast()
    }

    /// Capture the snapshot needed to restore a pane via Plan 3 §A.7.
    /// Returns nil if `paneId` doesn't resolve to any workspace's tree.
    /// Searches every tab (not just the active one) so closing a pane
    /// in a non-active tab still produces a valid snapshot with the
    /// correct `tabId`. The tab's name and index ride along so plan A's
    /// undo can recreate the tab when the close auto-closed it.
    func capturePaneSnapshot(paneId: UUID) -> PaneUndoSnapshot? {
        for ws in workspaces.workspaces {
            guard let tabIndex = ws.tabs.firstIndex(where: { $0.paneTree.allPaneIds.contains(paneId) })
            else { continue }
            let tab = ws.tabs[tabIndex]
            guard let pos = tab.paneTree.undoSnapshot(of: paneId) else { continue }
            return PaneUndoSnapshot(
                paneId: paneId,
                workspaceId: ws.id,
                tabId: tab.id,
                pane: pos.pane,
                parentSplit: pos.parentSplit,
                siblingFingerprintLeafId: pos.siblingFingerprintLeafId,
                capturedAt: Date(),
                tabName: tab.name,
                tabIndex: tabIndex
            )
        }
        return nil
    }

    /// Plan A: after an undo-able pane close, a tab left with an empty
    /// tree closes itself too when the workspace still has other tabs —
    /// the EmptyWorkspaceView placeholder is only for a workspace down
    /// to its last tab. Must run BEFORE the snapshots enter
    /// `paneUndoBuffer`: snapshots whose tab auto-closed are flagged so
    /// `WorkspaceController.restorePane` recreates the tab on undo.
    private func autoCloseEmptiedTabs(for snapshots: inout [PaneUndoSnapshot]) {
        var closedTabIds: Set<UUID> = []
        for snap in snapshots where !closedTabIds.contains(snap.tabId) {
            if workspaces.closeTabIfEmptiedByPaneClose(tabId: snap.tabId, in: snap.workspaceId) {
                closedTabIds.insert(snap.tabId)
            }
        }
        guard !closedTabIds.isEmpty else { return }
        // A batch can hold several panes from the same tab — flag them
        // all so the reversed batch restore recreates the tab on
        // whichever snapshot lands first.
        for i in snapshots.indices where closedTabIds.contains(snapshots[i].tabId) {
            snapshots[i].tabAutoClosed = true
        }
    }

    /// Final teardown of a quarantined slot: dispose every pane's
    /// PaneTerminalRegistry entry (kills the PTY) and release any
    /// related per-pane resources. Called after 5s elapses, or when a
    /// new close replaces the slot. Safe to call with leftover
    /// snapshots whose pane id has since been re-spawned — the registry
    /// dispose is keyed by id and a fresh re-spawned pane has a new
    /// UUID, so we won't accidentally kill it.
    private func finalizePaneUndoSlot(_ slot: PaneUndoBuffer.Slot) {
        let snapshots: [PaneUndoSnapshot]
        switch slot {
        case .single(let s): snapshots = [s]
        case .batch(let arr): snapshots = arr
        }
        for snap in snapshots {
            // Defensive: a snapshot whose pane was restored (slot popped
            // and replaced by a later close) should not kill the live
            // pane. Skip when the pane has reappeared in any tree.
            let stillInTree = workspaces.workspaces.contains {
                $0.tabs.contains(where: { $0.paneTree.allPaneIds.contains(snap.paneId) })
            }
            if stillInTree { continue }
            PaneTerminalRegistry.shared.dispose(paneId: snap.paneId)
            releasePaneResources(for: snap.paneId)
        }
    }

    /// Walks a pane tree looking for the leaf with `id`. Used by the
    /// cascade-close path to inspect the pane's `kind` before deciding
    /// whether to look for bonded browsers.
    private func paneInTree(_ node: PaneNode, id: UUID) -> Pane? {
        switch node {
        case .leaf(let p): return p.id == id ? p : nil
        case .split(_, _, _, let l, let r):
            return paneInTree(l, id: id) ?? paneInTree(r, id: id)
        }
    }

    /// Find a pane by id across ALL of the workspace's tabs (not just
    /// the active one) so pane-close paths work on background tabs too.
    private func paneInWorkspace(_ ws: Workspace, id: UUID) -> Pane? {
        for tab in ws.tabs {
            if let pane = paneInTree(tab.paneTree.root, id: id) { return pane }
        }
        return nil
    }

    private func activateAndFocus(paneId: UUID) {
        NSApp.activate(ignoringOtherApps: true)
        guard let ws = workspaces.workspaces.first(where: { ws in
            ws.tabs.contains(where: { $0.paneTree.allPaneIds.contains(paneId) })
        }) else { return }
        if workspaces.activeId != ws.id {
            workspaces.activate(id: ws.id)
        }
        workspaces.focusPane(paneId, in: ws.id)
    }

    private func syncFocusToRegistry() {
        let focused: UUID? = {
            guard let activeId = workspaces.activeId,
                  let ws = workspaces.workspaces.first(where: { $0.id == activeId })
            else { return nil }
            return ws.activeTab?.paneTree.focusedPaneId
        }()
        PaneAIRegistry.shared.setFocusedPane(focused)
        // A pane taking focus (e.g. the user clicked into a terminal)
        // confirms any in-flight sidebar rename — the click-away = commit
        // guarantee for clicks outside the sidebar, which the AppKit
        // click monitor in NustoRenameField does not reliably cover.
        WorkspaceTabRenameVM.commitActive()
    }

    /// True when the pane is currently rendered to the user — i.e.,
    /// belongs to the active workspace's pane tree. Computed
    /// synchronously from authoritative state so attention gating
    /// doesn't race the registry's lagged focus mirror.
    private func paneIsVisible(_ paneId: UUID) -> Bool {
        guard let activeId = workspaces.activeId,
              let ws = workspaces.workspaces.first(where: { $0.id == activeId })
        else { return false }
        return ws.activeTab?.paneTree.contains(paneId) ?? false
    }

    private func recomputeAtlasScope() {
        applyAtlasScope(from: settings.atlas)
    }

    private func applyAtlasScope(from atlas: SettingsModel.AtlasScope) {
        let cwds = workspaces.workspaces.compactMap { $0.cwd?.path }
        let merged = Array(Set(cwds + atlas.rememberedWorkspaceCwds)).sorted()
        var sourceMap: [MemorySource: Bool] = [:]
        for src in MemorySource.allCases {
            sourceMap[src] = atlas.isEnabled(src)
        }
        // `nil` means the effective GROK_HOME failed validation, not that
        // Atlas may silently fall back to `~/.grok`. Keep Grok memory out of
        // the scan until AppModel has a validated home selection.
        if grokHomeSelection == nil {
            sourceMap[.grokMemory] = false
        }
        memoryStore.scope = AtlasScanInput(
            enabledSources: sourceMap,
            customPaths: atlas.customPaths,
            obsidianVaultPath: atlas.obsidianVaultPath,
            customPathExtensions: Set(atlas.customPathExtensions),
            workspaceCwds: merged,
            grokHomeDirectory: grokHomeSelection?.url.path,
            grokHomeIdentity: grokHomeSelection?.identity
        )
    }

    func persist() throws {
        try settingsStore.save(settings)
        try persistence.save(workspaces: workspaces.workspaces, activeId: workspaces.activeId)
    }

    func saveState() {
        // Snapshot each running pane's current cwd into Pane.cwd before
        // serializing, so the next launch reopens panes back where the
        // user left them. No-op for panes whose terminal view never
        // realized in this session — they keep whatever cwd they had
        // last time around.
        workspaces.captureCurrentCwds()
        try? persistence.save(workspaces: workspaces.workspaces, activeId: workspaces.activeId)
        try? settingsStore.save(settings)
    }

    func contextStore(for paneId: UUID) -> ContextInventoryStore {
        if let s = contextStores[paneId] { return s }
        let s = ContextInventoryStore()
        contextStores[paneId] = s
        return s
    }

    func releaseContextStore(for paneId: UUID) {
        contextStores.removeValue(forKey: paneId)
    }

    @discardableResult
    func closeFocusedPane(in workspaceId: UUID) -> UUID? {
        guard let closedPaneId = workspaces.closeFocusedPane(in: workspaceId) else { return nil }
        releasePaneResources(for: closedPaneId)
        return closedPaneId
    }

    @discardableResult
    func closeWorkspace(id: UUID) -> [UUID] {
        let closedPaneIds = workspaces.close(id: id)
        closedPaneIds.forEach { releasePaneResources(for: $0) }
        NotificationCenter.default.post(
            name: .nustoWorkspaceClosed,
            object: nil,
            userInfo: ["id": id]
        )
        return closedPaneIds
    }

    /// Routes a close request through the AI-session check. If any pane in
    /// the workspace is currently running an AI CLI (claude / codex), we
    /// stage a confirmation modal via `pendingWorkspaceClose` instead of
    /// closing immediately — losing a live conversation by accident is
    /// the worst-case outcome here, so a one-tap confirmation is worth
    /// the friction. Plain shells (no detected AI) close right away.
    ///
    /// Both the sidebar context menu and the ⌘⇧W shortcut funnel through
    /// this entry point so behaviour is consistent.
    func requestCloseWorkspace(id: UUID) {
        guard let ws = workspaces.workspaces.first(where: { $0.id == id }) else { return }
        let aiCount = ws.paneItems().filter { $0.aiKind != nil }.count
        if aiCount == 0 {
            closeWorkspace(id: id)
        } else {
            pendingWorkspaceClose = PendingWorkspaceClose(
                id: id,
                name: ws.name,
                aiCount: aiCount
            )
        }
    }

    /// Confirm the staged close (modal "Close" button). Performs the close
    /// and clears the pending state so the modal dismisses.
    func confirmPendingWorkspaceClose() {
        guard let pending = pendingWorkspaceClose else { return }
        pendingWorkspaceClose = nil
        closeWorkspace(id: pending.id)
    }

    /// Cancel the staged close (modal "Cancel" button or scrim tap).
    /// No-op if no close is pending.
    func cancelPendingWorkspaceClose() {
        pendingWorkspaceClose = nil
    }

    // MARK: - Tab close lifecycle (mirrors workspace close)

    /// Routes a tab-close request through the AI-session check. If any pane
    /// in the tab is currently running an AI CLI (claude / codex), stages a
    /// confirmation modal via `pendingTabClose`. Plain shell tabs close right
    /// away and call `releasePaneResources` for every closed pane ID.
    func requestCloseTab(tabId: UUID, in workspaceId: UUID) {
        guard let ws = workspaces.workspaces.first(where: { $0.id == workspaceId }),
              let tab = ws.tabs.first(where: { $0.id == tabId }) else { return }
        let aiCount = tab.paneTree.allPaneIds.filter { paneId in
            PaneAIRegistry.shared.aiKindByPaneId[paneId] != nil
        }.count
        if aiCount == 0 {
            let closed = workspaces.closeTab(tabId: tabId, in: workspaceId)
            closed.forEach { releasePaneResources(for: $0) }
        } else {
            pendingTabClose = PendingTabClose(
                tabId: tabId,
                workspaceId: workspaceId,
                name: tab.name,
                aiCount: aiCount
            )
        }
    }

    func confirmPendingTabClose() {
        guard let pending = pendingTabClose else { return }
        pendingTabClose = nil
        let closed = workspaces.closeTab(tabId: pending.tabId, in: pending.workspaceId)
        closed.forEach { releasePaneResources(for: $0) }
    }

    func cancelPendingTabClose() {
        pendingTabClose = nil
    }

    /// Shows a transient one-line message in the workspace area's footer
    /// toast surface. Auto-clears after `duration`. Calling again before the
    /// auto-clear cancels the previous timer and replaces the toast.
    func showFooterToast(_ message: String, duration: TimeInterval = 2.0) {
        footerToastTask?.cancel()
        let toast = FooterToast(id: UUID(), message: message)
        footerToast = toast
        let nanos = UInt64(max(0, duration) * 1_000_000_000)
        footerToastTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: nanos)
            } catch {
                return // cancelled — newer toast won
            }
            if self?.footerToast?.id == toast.id {
                self?.footerToast = nil
            }
        }
    }

    // MARK: - Plan 3 §A.6 onboarding hint

    private static let paneCloseHintShownKey = "nusto.hint.paneClose.shown"

    /// Called whenever the total pane count changes. The first time it
    /// crosses ≥2 with no UserDefaults flag set, surfaces a 3s onboarding
    /// hint and persists the flag so it never shows again.
    private func maybeShowPaneCloseHint(totalPanes: Int) {
        guard totalPanes >= 2, allowsAutomaticUserDefaultsWrites else { return }
        let defaults = automaticUserDefaults
        guard !defaults.bool(forKey: Self.paneCloseHintShownKey) else { return }
        defaults.set(true, forKey: Self.paneCloseHintShownKey)
        paneCloseHintVisible = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            self?.paneCloseHintVisible = false
        }
    }

    private func releasePaneResources(for paneId: UUID) {
        releaseGrokPane(paneId)
        releaseContextStore(for: paneId)
        remoteStorage?.sessionRegistry.removeTerminal(paneId: paneId)
        PaneAIRegistry.shared.releasePaneData(for: paneId)
        BrowserRegistry.shared.unregister(paneId: paneId)
    }
}

/// Transient one-line message shown in the workspace area's footer toast
/// surface. Held in `AppModel.footerToast`; auto-cleared after a duration.
struct FooterToast: Equatable {
    let id: UUID
    let message: String
}

/// Snapshot of the workspace whose close is awaiting confirmation. Held
/// in `AppModel.pendingWorkspaceClose`; the close-confirm modal observes
/// it and renders when non-nil.
struct PendingWorkspaceClose: Equatable, Identifiable {
    let id: UUID
    let name: String
    let aiCount: Int
}

/// Snapshot of the tab whose close is awaiting AI-session confirmation.
/// Mirrors `PendingWorkspaceClose` at tab scope.
struct PendingTabClose: Equatable, Identifiable {
    var id: UUID { tabId }
    let tabId: UUID
    let workspaceId: UUID
    let name: String
    let aiCount: Int
}
