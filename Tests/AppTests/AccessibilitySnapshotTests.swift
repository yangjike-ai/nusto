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

/// The snapshot JS runs inside a live WKWebView; we can't execute it
/// here. These tests confirm the Swift-side string contains the
/// expected helper functions and ref attribute name so a typo would
/// fail CI even before we wire end-to-end smoke tests.
final class AccessibilitySnapshotTests: XCTestCase {
    func testBuildTreeJSIsNonEmpty() {
        XCTAssertFalse(AccessibilitySnapshot.buildTreeJS.isEmpty)
    }

    func testBuildTreeJSContainsRefAttributeName() {
        XCTAssertTrue(AccessibilitySnapshot.buildTreeJS.contains("data-nusto-ref"))
    }

    func testBuildTreeJSContainsExpectedHelpers() {
        for fn in ["refFor", "nameFor", "valueFor", "roleFor", "walk"] {
            XCTAssertTrue(
                AccessibilitySnapshot.buildTreeJS.contains("function \(fn)"),
                "expected helper function \(fn) in buildTreeJS"
            )
        }
    }

    func testBuildTreeJSReturnsSerializedJSON() {
        XCTAssertTrue(AccessibilitySnapshot.buildTreeJS.contains("JSON.stringify"))
    }
}
