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

final class WorkspacePersistenceMigrationTests: XCTestCase {

    /// A v1 workspaces.json snapshot, simplified. Two workspaces, one with a
    /// single pane, one with a split. activeId points to the first.
    private let v1JSON: String = #"""
    {
      "activeId": "11111111-1111-1111-1111-111111111111",
      "workspaces": [
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "name": "alpha",
          "cwd": null,
          "createdAt": "2026-05-01T00:00:00Z",
          "paneTree": {
            "root": { "leaf": { "id": "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", "kind": "terminal" } },
            "focusedPaneId": "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
          }
        },
        {
          "id": "22222222-2222-2222-2222-222222222222",
          "name": "beta",
          "cwd": null,
          "createdAt": "2026-05-02T00:00:00Z",
          "paneTree": {
            "root": { "leaf": { "id": "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB", "kind": "terminal" } },
            "focusedPaneId": "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"
          }
        }
      ]
    }
    """#

    func testLoad_migratesV1FileToV2Shape() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("workspaces.json")
        try v1JSON.data(using: .utf8)!.write(to: url)

        let p = WorkspacePersistence(directory: dir)
        let file = try p.load()

        XCTAssertEqual(file.workspaces.count, 2)
        let alpha = file.workspaces[0]
        XCTAssertEqual(alpha.name, "alpha")
        XCTAssertEqual(alpha.tabs.count, 1)
        XCTAssertEqual(alpha.tabs[0].name, "main")
        XCTAssertEqual(alpha.activeTabId, alpha.tabs[0].id)
        XCTAssertTrue(alpha.tabGroups.isEmpty)
        XCTAssertEqual(alpha.tabs[0].paneTree.focusedPaneId,
                       UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"))

        let beta = file.workspaces[1]
        XCTAssertEqual(beta.tabs.count, 1)
        XCTAssertEqual(beta.tabs[0].paneTree.focusedPaneId,
                       UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"))

        XCTAssertEqual(file.activeId,
                       UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
    }

    func testSave_writesV2Shape() throws {
        let dir = try makeTempDir()
        let p = WorkspacePersistence(directory: dir)
        let ws = Workspace(name: "alpha")
        try p.save(workspaces: [ws], activeId: ws.id)

        let raw = try String(contentsOf: dir.appendingPathComponent("workspaces.json"))
        XCTAssertTrue(raw.contains("\"schemaVersion\" : 2"))
        XCTAssertTrue(raw.contains("\"tabs\""))
        XCTAssertFalse(raw.contains("\"paneTree\" :"),
                       "v2 must not write the legacy top-level paneTree field on Workspace")
    }

    func testLoad_returnsEmptyWhenFileMissing() throws {
        let dir = try makeTempDir()
        let p = WorkspacePersistence(directory: dir)
        let file = try p.load()
        XCTAssertTrue(file.workspaces.isEmpty)
        XCTAssertNil(file.activeId)
    }

    // MARK: helpers
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-tabs-mig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
