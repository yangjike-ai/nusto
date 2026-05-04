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

import Foundation
import Combine

@MainActor
final class AppModel: ObservableObject {
    let workspaces: WorkspaceController
    @Published var settings: SettingsModel
    let quotaPoller = QuotaPoller()
    let memoryStore = MemoryStore()
    let paletteHost = PaletteHostController()
    let remote = RemoteController()
    let paneAIPoller = PaneAIPoller()
    private(set) var claudeTranscriptScanner: ClaudeTranscriptScanner!
    private(set) var claudeEventListener: NustoClaudeEventListener!
    private(set) var codexRolloutScanner: CodexRolloutScanner!
    private let persistence: WorkspacePersistence
    private let settingsStore: SettingsStore
    private var contextStores: [UUID: ContextInventoryStore] = [:]
    private var cancellables: Set<AnyCancellable> = []

    init(
        persistence: WorkspacePersistence = WorkspacePersistence(),
        settingsStore: SettingsStore = SettingsStore()
    ) {
        self.persistence = persistence
        self.settingsStore = settingsStore
        let restored = (try? persistence.load()) ?? .init(workspaces: [], activeId: nil)
        self.workspaces = WorkspaceController(initial: restored.workspaces)
        if let active = restored.activeId { self.workspaces.activate(id: active) }
        self.settings = settingsStore.load()
        remote.onSettingsChange = { [weak self] remote in
            self?.settings.remote = remote
            self?.saveState()
        }
        remote.apply(settings: self.settings.remote)
        // SwiftUI's @EnvironmentObject only tracks AppModel itself, not
        // WorkspaceController hanging off it. Without this republish, a
        // pane split / close / focus mutates WorkspaceController and the
        // UI doesn't redraw until something else (e.g. opening atlas)
        // forces a re-render. Forward objectWillChange so any view
        // observing AppModel sees workspace changes immediately.
        workspaces.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        remote.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Keep MemoryStore's scope in sync with the user's atlas
        // settings + the current set of workspace cwds. Atlas
        // refresh() reads this whenever it scans.
        recomputeAtlasScope()
        // Re-derive on settings or workspace changes.
        $settings
            .sink { [weak self] new in
                self?.applyAtlasScope(from: new.atlas)
                self?.remote.apply(settings: new.remote)
            }
            .store(in: &cancellables)
        workspaces.$workspaces
            .sink { [weak self] _ in self?.recomputeAtlasScope() }
            .store(in: &cancellables)

        // Seed codex defaults from ~/.codex/config.toml so the footer shows
        // the user's configured model + reasoning effort the moment a codex
        // pane is detected (npm CLI codex keeps live state in SQLite, not
        // JSONL — without this seed, the footer would fall back to a bare
        // "Codex" label until the rollout scanner happens to see data).
        let codexDefaults = CodexConfigReader.load()
        PaneAIRegistry.shared.codexDefaultModel = codexDefaults.model
        PaneAIRegistry.shared.codexDefaultEffort = codexDefaults.reasoningEffort

        // Seed claude effort from ~/.claude/settings.json (`effortLevel`).
        // Claude has no on-disk model default, so we only carry effort —
        // the model label stays at fallback `kind.displayName` until the
        // first assistant turn arrives in the transcript.
        PaneAIRegistry.shared.claudeDefaultEffort = ClaudeConfigReader.load().effortLevel

        // Detect what's running inside each pane's PTY so the sidebar
        // subtitle list and the per-pane AI footer can show live state.
        paneAIPoller.start()

        // Watch claude transcripts and feed per-pane context inventory
        // stores. The store provider is the same lazy lookup used by
        // PaneFooterBar's CTX popover, so the bar and the popover share
        // the same data.
        self.claudeTranscriptScanner = ClaudeTranscriptScanner(
            storeProvider: { [weak self] paneId in
                self?.contextStore(for: paneId) ?? ContextInventoryStore()
            }
        )
        claudeTranscriptScanner.start()

        // Hook acceleration: claude code SessionStart / Stop / Notification
        // events get bridged through /tmp/nusto-cc-events.jsonl by the
        // installed nusto-claude-hook script. The listener watches that
        // file and kicks the AI poller within ms of an event firing.
        // Idle (and harmless) when the hook isn't installed.
        self.claudeEventListener = NustoClaudeEventListener(poller: paneAIPoller)
        claudeEventListener.start()

        // Codex rollout transcripts: ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl.
        // Provides per-pane CTX bar / category fill for codex panes the same
        // way ClaudeTranscriptScanner does for claude panes.
        self.codexRolloutScanner = CodexRolloutScanner(
            storeProvider: { [weak self] paneId in
                self?.contextStore(for: paneId) ?? ContextInventoryStore()
            }
        )
        codexRolloutScanner.start()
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
        memoryStore.scope = AtlasScanInput(
            enabledSources: sourceMap,
            customPaths: atlas.customPaths,
            obsidianVaultPath: atlas.obsidianVaultPath,
            customPathExtensions: Set(atlas.customPathExtensions),
            workspaceCwds: merged
        )
    }

    func persist() throws {
        try settingsStore.save(settings)
        try persistence.save(workspaces: workspaces.workspaces, activeId: workspaces.activeId)
    }

    func saveState() {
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
        return closedPaneIds
    }

    private func releasePaneResources(for paneId: UUID) {
        releaseContextStore(for: paneId)
        remote.sessionRegistry.removeTerminal(paneId: paneId)
    }
}
