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

import XCTest
@testable import Nusto

final class AtlasWatchFilterTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/Users/test", isDirectory: true)

    func testTranscriptAppendDoesNotRefreshAtlas() {
        let changed = ["/Users/test/.claude/projects/x/session.jsonl"]

        XCTAssertFalse(AtlasWatchFilter.shouldRefresh(
            events: changed.map(fileEvent),
            scope: .defaultsLegacy,
            home: home
        ))
    }

    func testClaudeMemoryMarkdownRefreshesAtlas() {
        let changed = ["/Users/test/.claude/projects/x/memory/MEMORY.md"]

        XCTAssertTrue(AtlasWatchFilter.shouldRefresh(
            events: changed.map(fileEvent),
            scope: .defaultsLegacy,
            home: home
        ))
    }

    func testKimiAgentsMdRefreshesAtlas() {
        let changed = ["/Users/test/.kimi-code/AGENTS.md"]

        XCTAssertTrue(AtlasWatchFilter.shouldRefresh(
            events: changed.map(fileEvent),
            scope: .defaultsLegacy,
            home: home
        ))
    }

    func testKimiConfigTomlDoesNotRefreshAtlas() {
        // Only AGENTS.md is a memory source under ~/.kimi-code — the
        // high-churn config/session files must not trigger a rescan.
        let changed = ["/Users/test/.kimi-code/config.toml"]

        XCTAssertFalse(AtlasWatchFilter.shouldRefresh(
            events: changed.map(fileEvent),
            scope: .defaultsLegacy,
            home: home
        ))
    }

    func testGrokMemoryRefreshesButSessionTimelineDoesNot() {
        var scope = AtlasScanInput.defaultsLegacy
        scope.enabledSources[.grokMemory] = true
        XCTAssertTrue(AtlasWatchFilter.shouldRefresh(
            events: [fileEvent("/Users/test/.grok/memory/MEMORY.md")],
            scope: scope,
            home: home
        ))
        XCTAssertTrue(AtlasWatchFilter.shouldRefresh(
            events: [fileEvent("/Users/test/.grok/memory/project-a1b2c3d4/MEMORY.md")],
            scope: scope,
            home: home
        ))
        XCTAssertFalse(AtlasWatchFilter.shouldRefresh(
            events: [fileEvent("/Users/test/.grok/memory/project-a1b2c3d4/sessions/turn.md")],
            scope: scope,
            home: home
        ))
        XCTAssertFalse(AtlasWatchFilter.shouldRefresh(
            events: [fileEvent("/Users/test/.grok/memory/sessions/MEMORY.md")],
            scope: scope,
            home: home
        ))
        XCTAssertFalse(AtlasWatchFilter.shouldRefresh(
            events: [directoryEvent("/Users/test/.grok/memory/sessions")],
            scope: scope,
            home: home
        ))
    }

    func testLegacyBootstrapScopeDoesNotWatchDefaultGrokHome() {
        XCTAssertFalse(AtlasScanInput.defaultsLegacy.isEnabled(.grokMemory))
        XCTAssertFalse(AtlasWatchFilter.shouldRefresh(
            events: [fileEvent("/Users/test/.grok/memory/MEMORY.md")],
            scope: .defaultsLegacy,
            home: home
        ))
        XCTAssertFalse(
            AtlasWatchFilter.watchDirectories(scope: .defaultsLegacy, home: home)
                .contains("/Users/test/.grok/memory")
        )
    }

    func testGrokMemoryWatcherUsesEffectiveHomeOverride() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-grok-watch-\(UUID())", isDirectory: true)
        let customHome = root.appendingPathComponent("custom-grok", isDirectory: true)
        let memoryRoot = customHome.appendingPathComponent("memory", isDirectory: true)
        try FileManager.default.createDirectory(at: memoryRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var scope = disabledScope()
        scope.enabledSources[.grokMemory] = true
        scope.grokHomeDirectory = customHome.path
        scope.grokHomeIdentity = GrokHomeFileIdentity.capture(at: customHome)

        XCTAssertTrue(AtlasWatchFilter.shouldRefresh(
            events: [fileEvent(memoryRoot.appendingPathComponent("MEMORY.md").path)],
            scope: scope,
            home: root
        ))
        XCTAssertFalse(AtlasWatchFilter.shouldRefresh(
            events: [fileEvent(root.appendingPathComponent(".grok/memory/MEMORY.md").path)],
            scope: scope,
            home: root
        ))
        XCTAssertEqual(
            AtlasWatchFilter.watchDirectories(scope: scope, home: root),
            [memoryRoot.resolvingSymlinksInPath().path]
        )
    }

    func testGrokMemoryWatcherDoesNotFollowMemoryRootSymlink() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-grok-watch-link-\(UUID())", isDirectory: true)
        let grokHome = root.appendingPathComponent(".grok", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: grokHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: grokHome.appendingPathComponent("memory"),
            withDestinationURL: outside
        )
        defer { try? FileManager.default.removeItem(at: root) }
        var scope = disabledScope()
        scope.enabledSources[.grokMemory] = true
        scope.grokHomeDirectory = grokHome.path
        scope.grokHomeIdentity = GrokHomeFileIdentity.capture(at: grokHome)

        XCTAssertEqual(
            AtlasWatchFilter.watchDirectories(scope: scope, home: root),
            []
        )
        XCTAssertFalse(AtlasWatchFilter.shouldRefresh(
            events: [fileEvent(outside.appendingPathComponent("MEMORY.md").path)],
            scope: scope,
            home: root
        ))
    }

    func testDisabledSourceDoesNotRefreshOrCreateWatcher() {
        var scope = disabledScope()
        scope.workspaceCwds = ["/Users/test/project"]

        XCTAssertFalse(AtlasWatchFilter.shouldRefresh(
            events: [fileEvent("/Users/test/project/AGENTS.md")],
            scope: scope,
            home: home
        ))
        XCTAssertFalse(AtlasWatchFilter.watchDirectories(scope: scope, home: home)
            .contains("/Users/test/project"))
    }

    func testSymlinkCustomRootMatchesCanonicalEventPath() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-atlas-filter-\(UUID())", isDirectory: true)
        let real = base.appendingPathComponent("real", isDirectory: true)
        let link = base.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        defer { try? FileManager.default.removeItem(at: base) }

        var scope = disabledScope()
        scope.enabledSources[.customPath] = true
        scope.customPaths = [link.path]
        scope.customPathExtensions = ["md"]

        XCTAssertTrue(AtlasWatchFilter.shouldRefresh(
            events: [fileEvent(real.appendingPathComponent("memory.md").path)],
            scope: scope,
            home: home
        ))
        XCTAssertEqual(
            AtlasWatchFilter.watchDirectories(scope: scope, home: home),
            [real.resolvingSymlinksInPath().standardizedFileURL.path]
        )
    }

    func testResolvedScopeKeepsCanonicalSymlinkIdentityUntilScopeChanges() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-atlas-resolved-\(UUID())", isDirectory: true)
        let real = base.appendingPathComponent("real", isDirectory: true)
        let link = base.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        defer { try? FileManager.default.removeItem(at: base) }

        var scope = disabledScope()
        scope.enabledSources[.customPath] = true
        scope.customPaths = [link.path]
        scope.customPathExtensions = ["md"]
        let resolved = AtlasWatchFilter.resolve(scope: scope, home: home)

        try FileManager.default.removeItem(at: link)

        XCTAssertTrue(resolved.shouldRefresh(
            events: [fileEvent(real.appendingPathComponent("memory.md").path)]
        ))
    }

    func testParentDirectoryEventRefreshesEnabledWorkspaceSource() throws {
        let project = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-atlas-workspace-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: project) }
        var scope = disabledScope()
        scope.enabledSources[.agentsMd] = true
        scope.workspaceCwds = [project.path]

        XCTAssertTrue(AtlasWatchFilter.shouldRefresh(
            events: [directoryEvent(project.path)],
            scope: scope,
            home: home
        ))
        XCTAssertEqual(
            AtlasWatchFilter.watchDirectories(scope: scope, home: home),
            [project.resolvingSymlinksInPath().path]
        )
    }

    func testExplicitCustomJSONLOverridesClaudeTranscriptExclusion() {
        var scope = AtlasScanInput.defaultsLegacy
        scope.enabledSources[.customPath] = true
        scope.customPaths = ["/Users/test/.claude/projects/x"]
        scope.customPathExtensions = ["jsonl"]

        XCTAssertTrue(AtlasWatchFilter.shouldRefresh(
            events: [fileEvent("/Users/test/.claude/projects/x/session.jsonl")],
            scope: scope,
            home: home
        ))
    }

    func testCustomPathIgnoresUnconfiguredFileExtension() {
        var scope = disabledScope()
        scope.enabledSources[.customPath] = true
        scope.customPaths = ["/Users/test/custom"]
        scope.customPathExtensions = ["md"]

        XCTAssertFalse(AtlasWatchFilter.shouldRefresh(
            events: [fileEvent("/Users/test/custom/session.jsonl")],
            scope: scope,
            home: home
        ))
    }

    func testAbsentEnabledRootWatchesNearestExistingAncestor() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-atlas-absent-root-\(UUID())", isDirectory: true)
        let configuredRoot = base
            .appendingPathComponent("future", isDirectory: true)
            .appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        var scope = disabledScope()
        scope.enabledSources[.customPath] = true
        scope.customPaths = [configuredRoot.path]
        scope.customPathExtensions = ["md"]
        let resolved = AtlasWatchFilter.resolve(scope: scope, home: base)

        XCTAssertEqual(resolved.watchDirectories, [base.resolvingSymlinksInPath().path])

        try FileManager.default.createDirectory(at: configuredRoot, withIntermediateDirectories: true)
        let note = configuredRoot.appendingPathComponent("note.md")
        try Data("memory".utf8).write(to: note)
        XCTAssertTrue(resolved.shouldRefresh(events: [
            directoryEvent(configuredRoot.path),
            fileEvent(note.path),
        ]))
    }

    func testDottedDirectoryCreateDeleteAndRenameEventsRefresh() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-atlas-dotted-dir-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var scope = disabledScope()
        scope.enabledSources[.customPath] = true
        scope.customPaths = [root.path]
        scope.customPathExtensions = ["md"]
        let dottedDirectory = root.appendingPathComponent("release.v1", isDirectory: true).path
        let mutations: [FSEventStreamEventFlags] = [
            UInt32(kFSEventStreamEventFlagItemCreated),
            UInt32(kFSEventStreamEventFlagItemRemoved),
            UInt32(kFSEventStreamEventFlagItemRenamed),
        ]

        for mutation in mutations {
            let event = AtlasWatchFilter.Event(
                path: dottedDirectory,
                flags: UInt32(kFSEventStreamEventFlagItemIsDir) | mutation
            )
            XCTAssertTrue(AtlasWatchFilter.shouldRefresh(events: [event], scope: scope, home: root))
        }
    }

    func testExtensionlessAndDSStoreFileEventsDoNotRefresh() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-atlas-files-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var scope = disabledScope()
        scope.enabledSources[.customPath] = true
        scope.customPaths = [root.path]
        scope.customPathExtensions = ["md"]
        let fileFlags = UInt32(kFSEventStreamEventFlagItemIsFile)
            | UInt32(kFSEventStreamEventFlagItemCreated)
        let events = ["README", ".DS_Store"].map {
            AtlasWatchFilter.Event(path: root.appendingPathComponent($0).path, flags: fileFlags)
        }

        XCTAssertFalse(AtlasWatchFilter.shouldRefresh(events: events, scope: scope, home: root))
    }

    private func disabledScope() -> AtlasScanInput {
        AtlasScanInput(
            enabledSources: Dictionary(uniqueKeysWithValues: MemorySource.allCases.map { ($0, false) }),
            customPaths: [],
            obsidianVaultPath: nil,
            customPathExtensions: ["md", "markdown"],
            workspaceCwds: []
        )
    }

    private func fileEvent(_ path: String) -> AtlasWatchFilter.Event {
        AtlasWatchFilter.Event(
            path: path,
            flags: UInt32(kFSEventStreamEventFlagItemIsFile)
                | UInt32(kFSEventStreamEventFlagItemModified)
        )
    }

    private func directoryEvent(_ path: String) -> AtlasWatchFilter.Event {
        AtlasWatchFilter.Event(
            path: path,
            flags: UInt32(kFSEventStreamEventFlagItemIsDir)
                | UInt32(kFSEventStreamEventFlagItemModified)
        )
    }
}
