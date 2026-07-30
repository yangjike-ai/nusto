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

import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Nusto

final class TerminalSurfaceTailLinesTests: XCTestCase {
    func testReturnsAllWhenUnderLimit() {
        let input = "a\nb\nc"
        XCTAssertEqual(TerminalSurface.tailLines(input, maxLines: 10), "a\nb\nc")
    }

    func testReturnsLastNWhenOverLimit() {
        let input = (1...10).map(String.init).joined(separator: "\n")
        XCTAssertEqual(TerminalSurface.tailLines(input, maxLines: 3), "8\n9\n10")
    }

    func testHandlesEmpty() {
        XCTAssertEqual(TerminalSurface.tailLines("", maxLines: 5), "")
    }

    func testZeroMaxLinesReturnsEmpty() {
        XCTAssertEqual(TerminalSurface.tailLines("a\nb", maxLines: 0), "")
    }
}

@MainActor
final class GhosttyTerminalKeyTextTests: XCTestCase {
    func testControlCharactersAreRetranslatedWithoutControl() throws {
        let cases: [(control: String, plain: String, keyCode: Int)] = [
            ("\u{3}", "c", kVK_ANSI_C),
            ("\u{4}", "d", kVK_ANSI_D),
            ("\u{1A}", "z", kVK_ANSI_Z),
            ("\u{1C}", "\\", kVK_ANSI_Backslash),
        ]

        for testCase in cases {
            let event = try makeKeyEvent(
                characters: testCase.control,
                charactersIgnoringModifiers: testCase.plain,
                modifierFlags: [.control],
                keyCode: testCase.keyCode
            )
            XCTAssertEqual(
                GhosttyTerminalView.passthroughText(for: event),
                testCase.plain
            )
        }
    }

    func testOrdinaryTextPassesThroughUnchanged() throws {
        let event = try makeKeyEvent(
            characters: "c",
            charactersIgnoringModifiers: "c",
            modifierFlags: [],
            keyCode: kVK_ANSI_C
        )
        XCTAssertEqual(GhosttyTerminalView.passthroughText(for: event), "c")
    }

    func testPrivateUseFunctionKeyOmitsText() throws {
        let event = try makeKeyEvent(
            characters: "\u{F700}",
            charactersIgnoringModifiers: "\u{F700}",
            modifierFlags: [],
            keyCode: kVK_UpArrow
        )
        XCTAssertNil(GhosttyTerminalView.passthroughText(for: event))
    }

    private func makeKeyEvent(
        characters: String,
        charactersIgnoringModifiers: String,
        modifierFlags: NSEvent.ModifierFlags,
        keyCode: Int
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifierFlags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: charactersIgnoringModifiers,
                isARepeat: false,
                keyCode: UInt16(keyCode)
            )
        )
    }
}
