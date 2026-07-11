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

final class PerformanceFixtureTests: XCTestCase {
    func testWarmTenFixtureHasFiveWorkspacesAndTenTerminalTabs() {
        let state = PerformanceFixture.make(root: URL(fileURLWithPath: "/tmp/nusto-perf"))
        XCTAssertEqual(state.workspaces.count, 5)
        XCTAssertEqual(state.workspaces.flatMap(\.tabs).count, 10)
        XCTAssertTrue(state.workspaces.flatMap(\.tabs).flatMap { $0.paneTree.allPanes }.allSatisfy { $0.kind == .terminal })
        XCTAssertEqual(state.activeId, state.workspaces.first?.id)
    }

    func testHarnessSaveCannotChangeUserWorkspaceFile() throws {
        let userRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: userRoot, withIntermediateDirectories: true)
        let userFile = userRoot.appendingPathComponent("workspaces.json")
        try Data("user-state".utf8).write(to: userFile)
        let before = try Data(contentsOf: userFile)
        let harnessRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = PerformanceHarnessConfiguration(isolatedRoot: harnessRoot)
        let fixture = PerformanceFixture.make(root: harnessRoot)
        try config.workspacePersistence.save(workspaces: fixture.workspaces, activeId: fixture.activeId)
        XCTAssertEqual(try Data(contentsOf: userFile), before)
    }
}
