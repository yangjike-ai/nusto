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

    /// A v1 workspaces.json snapshot using the REAL on-disk format.
    /// Two workspaces, each with a single terminal pane. activeId points to the first.
    private let v1JSON: String = #"""
    {
      "activeId": "11111111-1111-1111-1111-111111111111",
      "workspaces": [
        {
          "createdAt": "2026-05-01T00:00:00Z",
          "id": "11111111-1111-1111-1111-111111111111",
          "name": "alpha",
          "paneTree": {
            "focusedPaneId": "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA",
            "root": {
              "kind": "leaf",
              "pane": {
                "cwd": "/tmp/alpha",
                "id": "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA",
                "kind": "terminal",
                "title": "Terminal"
              }
            }
          }
        },
        {
          "createdAt": "2026-05-02T00:00:00Z",
          "id": "22222222-2222-2222-2222-222222222222",
          "name": "beta",
          "paneTree": {
            "focusedPaneId": "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB",
            "root": {
              "kind": "leaf",
              "pane": {
                "cwd": "/tmp/beta",
                "id": "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB",
                "kind": "terminal",
                "title": "Terminal"
              }
            }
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

        let url = dir.appendingPathComponent("workspaces.json")
        let data = try Data(contentsOf: url)
        let raw = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(raw.contains("\"schemaVersion\" : 2"))
        XCTAssertTrue(raw.contains("\"tabs\""))

        // Verify the WORKSPACE envelope has no top-level "paneTree" field
        // (it lives inside tabs[]; the legacy top-level field is what A2 dropped).
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let workspaces = try XCTUnwrap(dict["workspaces"] as? [[String: Any]])
        XCTAssertNil(workspaces.first?["paneTree"],
                     "top-level Workspace.paneTree was removed in A2; tabs[].paneTree is fine.")
    }

    func testLoad_returnsEmptyWhenFileMissing() throws {
        let dir = try makeTempDir()
        let p = WorkspacePersistence(directory: dir)
        let file = try p.load()
        XCTAssertTrue(file.workspaces.isEmpty)
        XCTAssertNil(file.activeId)
    }

    /// Empirical check: this is the EXACT shape of a real on-disk v1 file.
    /// If this test ever fails, the migration is silently dropping users'
    /// workspaces. Do not change this fixture lightly.
    func testLoad_decodesRealOnDiskV1Format() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("workspaces.json")
        // Realistic v1: workspace has a terminal pane with title, cwd, id, kind.
        let realV1: String = #"""
        {
          "activeId" : "EFC3DCBC-B078-4205-816F-C6157D229CE0",
          "workspaces" : [
            {
              "createdAt" : "2026-05-02T16:32:05Z",
              "id" : "EFC3DCBC-B078-4205-816F-C6157D229CE0",
              "name" : "nusto",
              "paneTree" : {
                "focusedPaneId" : null,
                "isEmpty" : true,
                "root" : {
                  "kind" : "leaf",
                  "pane" : {
                    "cwd" : "\/Users\/quying\/work\/gitlab\/nusto",
                    "id" : "20FE46FA-6578-40A2-812F-67CD4D6CAEE1",
                    "kind" : "terminal",
                    "title" : "Terminal"
                  }
                }
              }
            }
          ]
        }
        """#
        try realV1.data(using: .utf8)!.write(to: url)

        let p = WorkspacePersistence(directory: dir)
        let file = try p.load()
        XCTAssertEqual(file.workspaces.count, 1)
        XCTAssertEqual(file.workspaces[0].name, "nusto")
        XCTAssertEqual(file.workspaces[0].tabs.count, 1)
        // The fixture has isEmpty=true (last pane was closed), so allPanes
        // returns []. Walk root directly to verify the pane id was decoded.
        let tree = file.workspaces[0].tabs[0].paneTree
        guard case .leaf(let pane) = tree.root else {
            return XCTFail("expected leaf root")
        }
        XCTAssertEqual(pane.id, UUID(uuidString: "20FE46FA-6578-40A2-812F-67CD4D6CAEE1"))
    }

    // MARK: helpers
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-tabs-mig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
