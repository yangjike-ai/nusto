// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
import SwiftUI
@testable import Nusto

final class AnimationTokenTests: XCTestCase {
    func testReduceMotionGateReturnsNilWhenEnabled() {
        XCTAssertNil(nustoAnimation(.nustoInline, reduceMotion: true))
        XCTAssertNil(nustoAnimation(.nustoModal, reduceMotion: true))
        XCTAssertNil(nustoAnimation(.nustoBar, reduceMotion: true))
    }

    func testReduceMotionGatePassesThroughWhenDisabled() {
        XCTAssertNotNil(nustoAnimation(.nustoInline, reduceMotion: false))
        XCTAssertNotNil(nustoAnimation(.nustoModal, reduceMotion: false))
        XCTAssertNotNil(nustoAnimation(.nustoBar, reduceMotion: false))
    }

    func testNustoInlineExists() {
        // Compile-time check — references must resolve.
        let _: Animation = .nustoInline
    }

    func testNustoModalAnimationExists() {
        let _: Animation = .nustoModal
    }

    func testNustoModalTransitionExists() {
        let _: AnyTransition = .nustoModal
    }
}
