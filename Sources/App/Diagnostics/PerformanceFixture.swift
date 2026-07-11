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
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
// GNU Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import Foundation

enum PerformanceFixture {
    static func make(root: URL) -> WorkspacePersistenceFile {
        let workspaces = (0..<5).map { index in
            var workspace = Workspace(name: "Perf \(index + 1)", cwd: root)
            let first = WorkspaceTab(
                name: "task-a",
                paneTree: PaneTree(.leaf(Pane(kind: .terminal, cwd: root.path)))
            )
            let second = WorkspaceTab(
                name: "task-b",
                paneTree: PaneTree(.leaf(Pane(kind: .terminal, cwd: root.path)))
            )
            workspace.tabs = [first, second]
            workspace.activeTabId = first.id
            return workspace
        }
        return WorkspacePersistenceFile(workspaces: workspaces, activeId: workspaces.first?.id)
    }
}

struct PerformanceHarnessConfiguration {
    let isolatedRoot: URL

    var workspacePersistence: WorkspacePersistence {
        WorkspacePersistence(directory: isolatedRoot)
    }

    var settingsStore: SettingsStore {
        SettingsStore(directory: isolatedRoot)
    }

    static func resolve(environment: [String: String]) -> Self? {
        #if DEBUG || PERFORMANCE_HARNESS
        guard environment["NUSTO_PERF_FIXTURE"] == "warm-ten",
              let root = environment["NUSTO_PERF_ROOT"] else { return nil }
        return Self(isolatedRoot: URL(fileURLWithPath: root, isDirectory: true))
        #else
        return nil
        #endif
    }
}
