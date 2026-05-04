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

@MainActor
final class WorkspacePersistenceTests: XCTestCase {
    var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-ws-\(UUID())")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testPersistence_savesAndLoadsWorkspaceList() throws {
        let store = WorkspacePersistence(directory: tempDir)
        let original = [Workspace(name: "A"), Workspace(name: "B")]
        try store.save(workspaces: original, activeId: original[1].id)

        let loaded = try store.load()
        XCTAssertEqual(loaded.workspaces.count, 2)
        XCTAssertEqual(loaded.workspaces.map(\.name), ["A", "B"])
        XCTAssertEqual(loaded.activeId, original[1].id)
    }

    func testPersistence_returnsEmpty_whenFileMissing() throws {
        let store = WorkspacePersistence(directory: tempDir)
        let loaded = try store.load()
        XCTAssertTrue(loaded.workspaces.isEmpty)
        XCTAssertNil(loaded.activeId)
    }

    func testPersistence_handlesCorruptFile() throws {
        let store = WorkspacePersistence(directory: tempDir)
        try Data("not-json".utf8).write(to: tempDir.appendingPathComponent("workspaces.json"))
        XCTAssertThrowsError(try store.load())
    }
}
