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
final class FinderServiceTests: XCTestCase {
    func testResolveDirectory_directoryURLPassesThrough() {
        let dir = FileManager.default.temporaryDirectory
        XCTAssertEqual(FinderService.resolveDirectory(from: dir), dir.standardizedFileURL)
    }

    func testResolveDirectory_fileURLReturnsParent() {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-finder-svc-test-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: tmp.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertEqual(
            FinderService.resolveDirectory(from: tmp),
            tmp.deletingLastPathComponent().standardizedFileURL
        )
    }

    func testUniqueWorkspaceName_appendsSuffixOnCollision() {
        let existing = ["nusto", "nusto (2)"]
        XCTAssertEqual(FinderService.uniqueWorkspaceName("nusto", existing: existing), "nusto (3)")
    }

    func testUniqueWorkspaceName_passesThroughWhenFree() {
        XCTAssertEqual(FinderService.uniqueWorkspaceName("solo", existing: ["other"]), "solo")
    }
}
