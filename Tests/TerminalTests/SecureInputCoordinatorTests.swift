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

final class SecureInputCoordinatorTests: XCTestCase {
    func testFirstAcquireEnables() {
        var enableCount = 0
        var disableCount = 0
        let c = SecureInputCoordinator(
            enable: { enableCount += 1 },
            disable: { disableCount += 1 }
        )
        c.acquire(paneId: UUID())
        XCTAssertEqual(enableCount, 1)
        XCTAssertEqual(disableCount, 0)
    }

    func testSecondAcquireDoesNotReEnable() {
        var enableCount = 0
        let c = SecureInputCoordinator(enable: { enableCount += 1 }, disable: {})
        c.acquire(paneId: UUID())
        c.acquire(paneId: UUID())
        XCTAssertEqual(enableCount, 1)
    }

    func testReleaseLastDisables() {
        var disableCount = 0
        let c = SecureInputCoordinator(enable: {}, disable: { disableCount += 1 })
        let a = UUID(); let b = UUID()
        c.acquire(paneId: a); c.acquire(paneId: b)
        c.release(paneId: a)
        XCTAssertEqual(disableCount, 0)
        c.release(paneId: b)
        XCTAssertEqual(disableCount, 1)
    }

    func testReleaseUnknownPaneIsNoop() {
        var disableCount = 0
        let c = SecureInputCoordinator(enable: {}, disable: { disableCount += 1 })
        c.release(paneId: UUID())
        XCTAssertEqual(disableCount, 0)
    }

    func testRepeatedAcquireSamePaneCountedOnce() {
        var enableCount = 0
        var disableCount = 0
        let c = SecureInputCoordinator(
            enable: { enableCount += 1 },
            disable: { disableCount += 1 }
        )
        let a = UUID()
        c.acquire(paneId: a)
        c.acquire(paneId: a)  // duplicate; set semantics
        c.release(paneId: a)
        XCTAssertEqual(enableCount, 1)
        XCTAssertEqual(disableCount, 1)
    }

    func testReleaseAllDisablesAndClears() {
        var disableCount = 0
        let c = SecureInputCoordinator(enable: {}, disable: { disableCount += 1 })
        c.acquire(paneId: UUID()); c.acquire(paneId: UUID())
        c.releaseAll()
        XCTAssertEqual(disableCount, 1)
        // Subsequent releaseAll on empty is a no-op.
        c.releaseAll()
        XCTAssertEqual(disableCount, 1)
    }
}
