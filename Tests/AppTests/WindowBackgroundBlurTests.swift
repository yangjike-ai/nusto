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
import AppKit
@testable import Nusto

final class WindowBackgroundBlurTests: XCTestCase {
    @MainActor
    func testApply_offScreenWindow_doesNotCrash() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: true   // defer so windowNumber stays <= 0
        )
        // No assertion — calling apply on an off-screen window must be a safe no-op.
        WindowBackgroundBlur.apply(to: window, radius: 30)
    }

    @MainActor
    func testApply_onScreenWindow_returns() {
        // We cannot assert the actual blur was applied (private API has no
        // public read-back). We only assert the call returns and does not
        // crash for an on-screen window.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.orderFront(nil)
        defer { window.close() }
        WindowBackgroundBlur.apply(to: window, radius: 20)
        WindowBackgroundBlur.apply(to: window, radius: 0)   // turning off
        WindowBackgroundBlur.apply(to: window, radius: 999) // clamps to 80 internally
    }
}
