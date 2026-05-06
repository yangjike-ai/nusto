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
import SwiftUI
@testable import Nusto

@MainActor
final class WorkspaceTabRenameTests: XCTestCase {
    func testRenameViewModel_initializesWithCurrentName() {
        let vm = WorkspaceTabRenameVM(initialName: "old")
        XCTAssertEqual(vm.draft, "old")
        XCTAssertFalse(vm.isEditing)
    }

    func testStartEditing_selectsAllText() {
        let vm = WorkspaceTabRenameVM(initialName: "ml-research")
        vm.startEditing()
        XCTAssertTrue(vm.isEditing)
    }

    func testCommit_appliesValidName() throws {
        let vm = WorkspaceTabRenameVM(initialName: "old")
        vm.startEditing()
        vm.draft = "new"
        let result = vm.commit()
        XCTAssertEqual(result, "new")
        XCTAssertFalse(vm.isEditing)
    }

    func testCommit_rejectsEmptyName() {
        let vm = WorkspaceTabRenameVM(initialName: "ok")
        vm.startEditing()
        vm.draft = "   "
        XCTAssertNil(vm.commit(), "Empty name returns nil")
        XCTAssertEqual(vm.draft, "ok", "Draft reverted")
        XCTAssertFalse(vm.isEditing)
    }

    func testCommit_clampsToMaxLength() {
        let vm = WorkspaceTabRenameVM(initialName: "ok")
        vm.startEditing()
        vm.draft = String(repeating: "a", count: 50)
        XCTAssertNil(vm.commit())
    }

    func testCancel_revertsToOriginal() {
        let vm = WorkspaceTabRenameVM(initialName: "ok")
        vm.startEditing()
        vm.draft = "different"
        vm.cancel()
        XCTAssertEqual(vm.draft, "ok")
        XCTAssertFalse(vm.isEditing)
    }
}
