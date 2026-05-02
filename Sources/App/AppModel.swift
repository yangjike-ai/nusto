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
    private let persistence: WorkspacePersistence
    private let settingsStore: SettingsStore
    private var contextStores: [UUID: ContextInventoryStore] = [:]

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
}
