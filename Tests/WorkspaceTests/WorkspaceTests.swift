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

final class WorkspaceTests: XCTestCase {
    func testWorkspace_hasUniqueIDByDefault() {
        let a = Workspace(name: "A")
        let b = Workspace(name: "B")
        XCTAssertNotEqual(a.id, b.id)
    }

    func testWorkspace_canBeRenamed() {
        var ws = Workspace(name: "Original")
        ws.name = "Renamed"
        XCTAssertEqual(ws.name, "Renamed")
    }

    func testWorkspace_serializesToJSON() throws {
        let ws = Workspace(name: "test", cwd: URL(fileURLWithPath: "/tmp"))
        let data = try JSONEncoder().encode(ws)
        let decoded = try JSONDecoder().decode(Workspace.self, from: data)
        XCTAssertEqual(decoded.id, ws.id)
        XCTAssertEqual(decoded.name, ws.name)
        XCTAssertEqual(decoded.cwd, ws.cwd)
    }

    func testWorkspace_namingValidatesNonEmpty() {
        XCTAssertThrowsError(try Workspace.validateName(""))
        XCTAssertNoThrow(try Workspace.validateName("Workspace 1"))
    }

    func testWorkspace_nameMaxLength() {
        let tooLong = String(repeating: "a", count: 41)
        XCTAssertThrowsError(try Workspace.validateName(tooLong))
        XCTAssertNoThrow(try Workspace.validateName(String(repeating: "a", count: 40)))
    }
}

extension WorkspaceTests {
    func testWorkspace_hasInitialPaneTree() {
        let ws = Workspace(name: "test")
        XCTAssertEqual(ws.paneTree.leafCount, 1)
    }

    func testWorkspace_serializesPaneTree() throws {
        var ws = Workspace(name: "test")
        guard case .leaf(let pane) = ws.paneTree.root else { XCTFail(); return }
        ws.paneTree.splitRight(of: pane.id, with: Pane(kind: .terminal))
        let data = try JSONEncoder().encode(ws)
        let decoded = try JSONDecoder().decode(Workspace.self, from: data)
        XCTAssertEqual(decoded.paneTree.leafCount, 2)
    }

    func testInit_withCwd_seedsInitialPaneCwd() {
        let url = URL(fileURLWithPath: "/tmp/nusto-spec-init")
        let ws = Workspace(name: "spec", cwd: url)
        guard case .leaf(let pane) = ws.paneTree.root else {
            return XCTFail("Expected single leaf in fresh workspace")
        }
        XCTAssertEqual(pane.cwd, "/tmp/nusto-spec-init")
    }

    func testInit_withoutCwd_initialPaneCwdIsNil() {
        let ws = Workspace(name: "no-cwd")
        guard case .leaf(let pane) = ws.paneTree.root else {
            return XCTFail("Expected single leaf")
        }
        XCTAssertNil(pane.cwd)
    }
}
