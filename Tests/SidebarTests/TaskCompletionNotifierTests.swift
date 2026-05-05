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
import UserNotifications
@testable import Nusto

@MainActor
final class TaskCompletionNotifierTests: XCTestCase {
    func testMakeRequest_legacyClaudeKindUsesDisplayName() {
        let notifier = TaskCompletionNotifier()
        let req = notifier.makeRequest(paneId: UUID(),
                                       kind: .claudeCode,
                                       cwd: "/var/folders/test",
                                       titleOverride: nil,
                                       bodyOverride: nil)
        XCTAssertEqual(req.content.title, "Claude Code — task finished")
        XCTAssertEqual(req.content.body, "/var/folders/test")
    }

    func testMakeRequest_overridesReplaceTitleAndBody() {
        let notifier = TaskCompletionNotifier()
        let req = notifier.makeRequest(paneId: UUID(),
                                       kind: .claudeCode,
                                       cwd: nil,
                                       titleOverride: "build done",
                                       bodyOverride: "27 files compiled")
        XCTAssertEqual(req.content.title, "build done")
        XCTAssertEqual(req.content.body, "27 files compiled")
    }

    func testMakeRequest_paneIdGoesIntoUserInfo() {
        let id = UUID()
        let notifier = TaskCompletionNotifier()
        let req = notifier.makeRequest(paneId: id, kind: .codex, cwd: nil,
                                       titleOverride: nil, bodyOverride: nil)
        XCTAssertEqual(req.identifier, id.uuidString)
        XCTAssertEqual(req.content.userInfo["paneId"] as? String, id.uuidString)
    }

    func testMakeRequest_nilKindAndNoOverridesProducesGenericTitle() {
        let notifier = TaskCompletionNotifier()
        let req = notifier.makeRequest(paneId: UUID(), kind: nil, cwd: nil,
                                       titleOverride: nil, bodyOverride: nil)
        XCTAssertEqual(req.content.title, "Notification")
        XCTAssertEqual(req.content.body, "")
    }
}
