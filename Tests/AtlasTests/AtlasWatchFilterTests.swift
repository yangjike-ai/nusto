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
            changedPaths: changed,
            scope: .defaultsLegacy,
            home: home
        ))
    }

    func testClaudeMemoryMarkdownRefreshesAtlas() {
        let changed = ["/Users/test/.claude/projects/x/memory/MEMORY.md"]

        XCTAssertTrue(AtlasWatchFilter.shouldRefresh(
            changedPaths: changed,
            scope: .defaultsLegacy,
            home: home
        ))
    }

    func testDisabledSourceDoesNotRefreshOrCreateWatcher() {
        var scope = disabledScope()
        scope.workspaceCwds = ["/Users/test/project"]

        XCTAssertFalse(AtlasWatchFilter.shouldRefresh(
            changedPaths: ["/Users/test/project/AGENTS.md"],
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
            changedPaths: [real.appendingPathComponent("memory.md").path],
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
            changedPaths: [real.appendingPathComponent("memory.md").path]
        ))
    }

    func testParentDirectoryEventRefreshesEnabledWorkspaceSource() {
        var scope = disabledScope()
        scope.enabledSources[.agentsMd] = true
        scope.workspaceCwds = ["/Users/test/project"]

        XCTAssertTrue(AtlasWatchFilter.shouldRefresh(
            changedPaths: ["/Users/test/project"],
            scope: scope,
            home: home
        ))
        XCTAssertEqual(
            AtlasWatchFilter.watchDirectories(scope: scope, home: home),
            ["/Users/test/project"]
        )
    }

    func testExplicitCustomJSONLOverridesClaudeTranscriptExclusion() {
        var scope = AtlasScanInput.defaultsLegacy
        scope.enabledSources[.customPath] = true
        scope.customPaths = ["/Users/test/.claude/projects/x"]
        scope.customPathExtensions = ["jsonl"]

        XCTAssertTrue(AtlasWatchFilter.shouldRefresh(
            changedPaths: ["/Users/test/.claude/projects/x/session.jsonl"],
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
            changedPaths: ["/Users/test/custom/session.jsonl"],
            scope: scope,
            home: home
        ))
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
}
