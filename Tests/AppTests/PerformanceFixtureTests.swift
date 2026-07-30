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

import XCTest
@testable import Nusto

@MainActor
final class PerformanceFixtureTests: XCTestCase {
    func testWarmTenFixtureHasFiveWorkspacesAndTenTerminalTabs() {
        let state = PerformanceFixture.make(root: URL(fileURLWithPath: "/tmp/nusto-perf"))
        XCTAssertEqual(state.workspaces.count, 5)
        XCTAssertEqual(state.workspaces.flatMap(\.tabs).count, 10)
        XCTAssertTrue(state.workspaces.flatMap(\.tabs).flatMap { $0.paneTree.allPanes }.allSatisfy { $0.kind == .terminal })
        XCTAssertEqual(state.activeId, state.workspaces.first?.id)
    }

    func testHarnessResolutionRequiresKnownFixtureAndPreservesRoot() {
        let root = URL(fileURLWithPath: "/tmp/nusto-perf-enabled", isDirectory: true)

        XCTAssertNil(PerformanceHarnessConfiguration.resolve(environment: [:]))
        XCTAssertNil(PerformanceHarnessConfiguration.resolve(environment: [
            "NUSTO_PERF_FIXTURE": "other",
            "NUSTO_PERF_ROOT": root.path
        ]))
        XCTAssertNil(PerformanceHarnessConfiguration.resolve(environment: [
            "NUSTO_PERF_FIXTURE": "warm-ten"
        ]))
        XCTAssertEqual(
            PerformanceHarnessConfiguration.resolve(environment: [
                "NUSTO_PERF_FIXTURE": "warm-ten",
                "NUSTO_PERF_ROOT": root.path
            ])?.isolatedRoot,
            root
        )
        XCTAssertEqual(
            PerformanceHarnessConfiguration.resolve(environment: [
                "NUSTO_PERF_FIXTURE": "local-pipelines",
                "NUSTO_PERF_ROOT": root.path
            ])?.fixture,
            .localPipelines
        )
        XCTAssertTrue(
            PerformanceHarnessConfiguration.resolve(environment: [
                "NUSTO_PERF_FIXTURE": "local-pipelines",
                "NUSTO_PERF_ROOT": root.path
            ])?.initialState.workspaces
                .flatMap(\.tabs)
                .flatMap { $0.paneTree.allPanes }
                .isEmpty == true
        )
    }

    func testHarnessLaunchPolicyDisablesMaintenanceAndAutomaticUserDefaultsWrites() {
        let policy = PerformanceHarnessPolicy.resolve(environment: [
            "NUSTO_PERF_FIXTURE": "warm-ten",
            "NUSTO_PERF_ROOT": "/tmp/nusto-perf-policy"
        ])

        XCTAssertTrue(policy.isActive)
        XCTAssertFalse(policy.allowsLaunchMaintenance)
        XCTAssertFalse(policy.allowsAutomaticUserDefaultsWrites)

        let normalPolicy = PerformanceHarnessPolicy.resolve(environment: [:])
        XCTAssertFalse(normalPolicy.isActive)
        XCTAssertTrue(normalPolicy.allowsLaunchMaintenance)
        XCTAssertTrue(normalPolicy.allowsAutomaticUserDefaultsWrites)
    }

    func testDisabledHarnessBootstrapUsesInjectedDefaultStores() throws {
        let defaultRoot = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: defaultRoot) }
        let persisted = [Workspace(name: "Persisted user workspace")]
        let persistence = WorkspacePersistence(directory: defaultRoot)
        try persistence.save(workspaces: persisted, activeId: persisted[0].id)
        var settings = SettingsModel.defaults
        settings.general.languageOverride = "en"
        let settingsStore = SettingsStore(directory: defaultRoot)
        try settingsStore.save(settings)

        let bootstrap = AppBootstrap.make(
            environment: [:],
            defaultWorkspacePersistence: persistence,
            defaultSettingsStore: settingsStore,
            startsBackgroundServices: false
        )

        XCTAssertEqual(bootstrap.appModel.workspaces.workspaces.map(\.name), ["Persisted user workspace"])
        XCTAssertEqual(bootstrap.appModel.settings.general.languageOverride, "en")
        XCTAssertEqual(bootstrap.startupLanguageOverride, "en")
    }

    func testEnabledHarnessBootstrapUsesOnlyIsolatedRoot() throws {
        let userRoot = try makeTemporaryDirectory()
        let harnessRoot = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: userRoot)
            try? FileManager.default.removeItem(at: harnessRoot)
        }

        let userPersistence = WorkspacePersistence(directory: userRoot)
        let userWorkspaces = [Workspace(name: "User workspace")]
        try userPersistence.save(workspaces: userWorkspaces, activeId: userWorkspaces[0].id)
        var userSettings = SettingsModel.defaults
        userSettings.general.languageOverride = "en"
        let userSettingsStore = SettingsStore(directory: userRoot)
        try userSettingsStore.save(userSettings)

        var harnessSettings = SettingsModel.defaults
        harnessSettings.general.languageOverride = "zh-Hans"
        try SettingsStore(directory: harnessRoot).save(harnessSettings)

        let userWorkspaceFile = userRoot.appendingPathComponent("workspaces.json")
        let userSettingsFile = userRoot.appendingPathComponent("settings.json")
        let workspaceBefore = try Data(contentsOf: userWorkspaceFile)
        let settingsBefore = try Data(contentsOf: userSettingsFile)

        let bootstrap = AppBootstrap.make(
            environment: [
                "NUSTO_PERF_FIXTURE": "warm-ten",
                "NUSTO_PERF_ROOT": harnessRoot.path
            ],
            defaultWorkspacePersistence: userPersistence,
            defaultSettingsStore: userSettingsStore,
            startsBackgroundServices: false
        )

        XCTAssertEqual(bootstrap.appModel.workspaces.workspaces.count, 5)
        XCTAssertEqual(bootstrap.appModel.workspaces.workspaces.flatMap(\.tabs).count, 10)
        XCTAssertEqual(bootstrap.appModel.settings.general.languageOverride, "zh-Hans")
        XCTAssertEqual(bootstrap.startupLanguageOverride, "zh-Hans")

        try bootstrap.appModel.persist()

        XCTAssertEqual(try Data(contentsOf: userWorkspaceFile), workspaceBefore)
        XCTAssertEqual(try Data(contentsOf: userSettingsFile), settingsBefore)
        XCTAssertEqual(try WorkspacePersistence(directory: harnessRoot).load().workspaces.count, 5)
        XCTAssertEqual(SettingsStore(directory: harnessRoot).load().general.languageOverride, "zh-Hans")
    }

    func testHarnessBootstrapDefaultsBackgroundServicesOffAndSkipsPaneHintDefaultsWrite() throws {
        let harnessRoot = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: harnessRoot) }
        let suiteName = "nusto-performance-policy-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let bootstrap = AppBootstrap.make(
            environment: [
                "NUSTO_PERF_FIXTURE": "warm-ten",
                "NUSTO_PERF_ROOT": harnessRoot.path
            ],
            automaticUserDefaults: defaults
        )

        XCTAssertFalse(bootstrap.startsBackgroundServices)
        XCTAssertFalse(bootstrap.appModel.memoryStore._test_hasBackgroundScheduling)
        XCTAssertFalse(bootstrap.appModel.quotaPoller._test_hasBackgroundScheduling)
        XCTAssertNil(defaults.object(forKey: "nusto.hint.paneClose.shown"))
    }

    func testLocalPipelineHarnessUsesEmptyIsolatedStateAndDisablesAppServices() throws {
        let harnessRoot = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: harnessRoot) }

        let bootstrap = AppBootstrap.make(environment: [
            "NUSTO_PERF_FIXTURE": "local-pipelines",
            "NUSTO_PERF_ROOT": harnessRoot.path,
        ])

        XCTAssertEqual(bootstrap.appModel.workspaces.workspaces.count, 1)
        XCTAssertTrue(
            bootstrap.appModel.workspaces.workspaces
                .flatMap(\.tabs)
                .flatMap { $0.paneTree.allPanes }
                .isEmpty
        )
        XCTAssertFalse(bootstrap.startsBackgroundServices)
        XCTAssertFalse(bootstrap.appModel.memoryStore._test_hasBackgroundScheduling)
        XCTAssertFalse(bootstrap.appModel.quotaPoller._test_hasBackgroundScheduling)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-performance-fixture-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
