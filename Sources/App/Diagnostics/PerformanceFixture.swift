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
    enum Fixture: String {
        case warmTen = "warm-ten"
        case localPipelines = "local-pipelines"
    }

    let fixture: Fixture
    let isolatedRoot: URL

    var workspacePersistence: WorkspacePersistence {
        WorkspacePersistence(directory: isolatedRoot)
    }

    var settingsStore: SettingsStore {
        SettingsStore(directory: isolatedRoot)
    }

    var initialState: WorkspacePersistenceFile {
        switch fixture {
        case .warmTen:
            return PerformanceFixture.make(root: isolatedRoot)
        case .localPipelines:
            var workspace = Workspace(name: "Local pipeline harness", cwd: isolatedRoot)
            var tab = workspace.tabs[0]
            if let paneID = tab.paneTree.focusedPaneId {
                tab.paneTree.close(paneId: paneID)
            }
            workspace.tabs = [tab]
            workspace.activeTabId = tab.id
            return WorkspacePersistenceFile(
                workspaces: [workspace],
                activeId: workspace.id
            )
        }
    }

    static func resolve(environment: [String: String]) -> Self? {
        #if DEBUG || PERFORMANCE_HARNESS
        guard let fixtureName = environment["NUSTO_PERF_FIXTURE"],
              let fixture = Fixture(rawValue: fixtureName),
              let root = environment["NUSTO_PERF_ROOT"] else { return nil }
        return Self(
            fixture: fixture,
            isolatedRoot: URL(fileURLWithPath: root, isDirectory: true)
        )
        #else
        return nil
        #endif
    }
}

struct PerformanceHarnessPolicy {
    let isActive: Bool

    var allowsLaunchMaintenance: Bool { !isActive }
    var allowsAutomaticUserDefaultsWrites: Bool { !isActive }

    static func resolve(environment: [String: String]) -> Self {
        Self(isActive: PerformanceHarnessConfiguration.resolve(environment: environment) != nil)
    }
}

@MainActor
struct AppBootstrap {
    let appModel: AppModel
    let settingsStore: SettingsStore
    let launchPolicy: PerformanceHarnessPolicy
    let startsBackgroundServices: Bool

    var startupLanguageOverride: String {
        settingsStore.load().general.languageOverride
    }

    static func make(
        environment: [String: String],
        defaultWorkspacePersistence: WorkspacePersistence = WorkspacePersistence(),
        defaultSettingsStore: SettingsStore = SettingsStore(),
        startsBackgroundServices: Bool? = nil,
        automaticUserDefaults: UserDefaults = .standard
    ) -> Self {
        let harness = PerformanceHarnessConfiguration.resolve(environment: environment)
        let launchPolicy = PerformanceHarnessPolicy.resolve(environment: environment)
        let persistence = harness?.workspacePersistence ?? defaultWorkspacePersistence
        let settingsStore = harness?.settingsStore ?? defaultSettingsStore
        let resolvedStartsBackgroundServices = startsBackgroundServices
            ?? (launchPolicy.isActive ? false : AppModel.defaultStartsBackgroundServices)
        let appModel = AppModel(
            persistence: persistence,
            settingsStore: settingsStore,
            startsBackgroundServices: resolvedStartsBackgroundServices,
            initialState: harness?.initialState,
            automaticUserDefaults: automaticUserDefaults,
            allowsAutomaticUserDefaultsWrites: launchPolicy.allowsAutomaticUserDefaultsWrites
        )
        return Self(
            appModel: appModel,
            settingsStore: settingsStore,
            launchPolicy: launchPolicy,
            startsBackgroundServices: resolvedStartsBackgroundServices
        )
    }
}
