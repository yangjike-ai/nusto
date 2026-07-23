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
    func testAcquireUnfocusedPaneDoesNotEnable() {
        var enableCount = 0
        let c = SecureInputCoordinator(enable: { enableCount += 1 }, disable: {})
        c.acquire(paneId: UUID())
        XCTAssertEqual(enableCount, 0)
    }

    func testAcquireFocusedPaneEnables() {
        var enableCount = 0
        var disableCount = 0
        let c = SecureInputCoordinator(
            enable: { enableCount += 1 },
            disable: { disableCount += 1 }
        )
        let a = UUID()
        c.acquire(paneId: a)
        c.setFocused(true, paneId: a)
        XCTAssertEqual(enableCount, 1)
        XCTAssertEqual(disableCount, 0)
    }

    func testFocusBeforeAcquireAlsoEnables() {
        var enableCount = 0
        let c = SecureInputCoordinator(enable: { enableCount += 1 }, disable: {})
        let a = UUID()
        c.setFocused(true, paneId: a)
        XCTAssertEqual(enableCount, 0)
        c.acquire(paneId: a)
        XCTAssertEqual(enableCount, 1)
    }

    func testSecondAcquireDoesNotReEnable() {
        var enableCount = 0
        let c = SecureInputCoordinator(enable: { enableCount += 1 }, disable: {})
        let a = UUID(); let b = UUID()
        c.acquire(paneId: a)
        c.acquire(paneId: b)
        c.setFocused(true, paneId: a)
        c.setFocused(true, paneId: b)
        XCTAssertEqual(enableCount, 1)
    }

    func testReleaseLastFocusedHolderDisables() {
        var disableCount = 0
        let c = SecureInputCoordinator(enable: {}, disable: { disableCount += 1 })
        let a = UUID(); let b = UUID()
        c.acquire(paneId: a); c.acquire(paneId: b)
        c.setFocused(true, paneId: a); c.setFocused(true, paneId: b)
        c.release(paneId: a)
        XCTAssertEqual(disableCount, 0)  // b still holds + focused
        c.release(paneId: b)
        XCTAssertEqual(disableCount, 1)
    }

    func testBlurDisablesWhileHolding() {
        var enableCount = 0
        var disableCount = 0
        let c = SecureInputCoordinator(
            enable: { enableCount += 1 },
            disable: { disableCount += 1 }
        )
        let a = UUID()
        c.acquire(paneId: a)
        c.setFocused(true, paneId: a)
        XCTAssertEqual(enableCount, 1)
        c.setFocused(false, paneId: a)
        XCTAssertEqual(disableCount, 1)
    }

    func testFocusOnNonHolderDoesNotEnable() {
        var enableCount = 0
        let c = SecureInputCoordinator(enable: { enableCount += 1 }, disable: {})
        let holder = UUID(); let other = UUID()
        c.acquire(paneId: holder)
        c.setFocused(true, paneId: other)
        XCTAssertEqual(enableCount, 0)
    }

    func testResignActiveDisablesAndBecomeActiveReapplies() {
        var enableCount = 0
        var disableCount = 0
        let c = SecureInputCoordinator(
            enable: { enableCount += 1 },
            disable: { disableCount += 1 }
        )
        let a = UUID()
        c.acquire(paneId: a)
        c.setFocused(true, paneId: a)
        XCTAssertEqual(enableCount, 1)
        c.setAppActive(false)
        XCTAssertEqual(disableCount, 1)
        c.setAppActive(true)
        XCTAssertEqual(enableCount, 2)
    }

    func testAcquireWhileInactiveDoesNotEnable() {
        var enableCount = 0
        let c = SecureInputCoordinator(enable: { enableCount += 1 }, disable: {})
        let a = UUID()
        c.setAppActive(false)
        c.acquire(paneId: a)
        c.setFocused(true, paneId: a)
        XCTAssertEqual(enableCount, 0)
        c.setAppActive(true)
        XCTAssertEqual(enableCount, 1)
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
        c.setFocused(true, paneId: a)
        c.release(paneId: a)
        XCTAssertEqual(enableCount, 1)
        XCTAssertEqual(disableCount, 1)
    }

    func testReleaseAllDisablesAndClears() {
        var disableCount = 0
        let c = SecureInputCoordinator(enable: {}, disable: { disableCount += 1 })
        let a = UUID()
        c.acquire(paneId: a); c.acquire(paneId: UUID())
        c.setFocused(true, paneId: a)
        c.releaseAll()
        XCTAssertEqual(disableCount, 1)
        // Subsequent releaseAll on empty is a no-op.
        c.releaseAll()
        XCTAssertEqual(disableCount, 1)
    }
}
