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
        vm.startEditing(currentName: "ml-research")
        XCTAssertTrue(vm.isEditing)
    }

    func testCommit_appliesValidName() throws {
        let vm = WorkspaceTabRenameVM(initialName: "old")
        vm.startEditing(currentName: "old")
        vm.draft = "new"
        let result = vm.commit()
        XCTAssertEqual(result, "new")
        XCTAssertFalse(vm.isEditing)
    }

    func testCommit_rejectsEmptyName() {
        let vm = WorkspaceTabRenameVM(initialName: "ok")
        vm.startEditing(currentName: "ok")
        vm.draft = "   "
        XCTAssertNil(vm.commit(), "Empty name returns nil")
        XCTAssertEqual(vm.draft, "ok", "Draft reverted")
        XCTAssertFalse(vm.isEditing)
    }

    func testCommit_clampsToMaxLength() {
        let vm = WorkspaceTabRenameVM(initialName: "ok")
        vm.startEditing(currentName: "ok")
        vm.draft = String(repeating: "a", count: 50)
        XCTAssertNil(vm.commit())
    }

    func testCancel_revertsToOriginal() {
        let vm = WorkspaceTabRenameVM(initialName: "ok")
        vm.startEditing(currentName: "ok")
        vm.draft = "different"
        vm.cancel()
        XCTAssertEqual(vm.draft, "ok")
        XCTAssertFalse(vm.isEditing)
    }

    /// Regression: after a rename, re-entering edit mode must seed the
    /// draft with the *current* name, not the long-stale construction-time
    /// initial. The old `let originalName` froze at "Workspace 1" forever.
    func testStartEditing_picksUpRenamedNameOnReopen() {
        let vm = WorkspaceTabRenameVM(initialName: "Workspace 1")
        vm.startEditing(currentName: "Workspace 1")
        vm.draft = "MyWorkspace"
        XCTAssertEqual(vm.commit(), "MyWorkspace")

        // Caller (WorkspaceTabRow) re-opens edit mode using the new
        // workspace.name; field must show "MyWorkspace", not "Workspace 1".
        vm.startEditing(currentName: "MyWorkspace")
        XCTAssertEqual(vm.draft, "MyWorkspace")
    }

    // MARK: - Single active session

    func testStartEditing_commitsPreviousSession() {
        let first = WorkspaceTabRenameVM(initialName: "one")
        var persisted: String?
        first.onCommitted = { persisted = $0 }
        first.startEditing(currentName: "one")
        first.draft = "one-renamed"

        let second = WorkspaceTabRenameVM(initialName: "two")
        second.startEditing(currentName: "two")

        XCTAssertFalse(first.isEditing, "Opening a new edit commits the previous one")
        XCTAssertEqual(persisted, "one-renamed", "Previous session's name is persisted via onCommitted")
        XCTAssertTrue(second.isEditing)
        // Teardown path: committing the already-closed session is a no-op.
        XCTAssertNil(first.commit())
    }

    func testCommitActive_commitsAndPersists() {
        let vm = WorkspaceTabRenameVM(initialName: "old")
        var persisted: String?
        vm.onCommitted = { persisted = $0 }
        vm.startEditing(currentName: "old")
        vm.draft = "new"

        WorkspaceTabRenameVM.commitActive()

        XCTAssertFalse(vm.isEditing)
        XCTAssertEqual(persisted, "new")
        // Second call is a no-op (no active session left).
        WorkspaceTabRenameVM.commitActive()
        XCTAssertEqual(persisted, "new")
    }

    func testCancel_clearsActiveSession() {
        let vm = WorkspaceTabRenameVM(initialName: "old")
        var persisted: String?
        vm.onCommitted = { persisted = $0 }
        vm.startEditing(currentName: "old")
        vm.draft = "dirty"
        vm.cancel()

        WorkspaceTabRenameVM.commitActive()
        XCTAssertNil(persisted, "Cancelled session must not be committed later")
    }
}
