// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
import simd
@testable import Nusto

@MainActor
final class ViewportTests: XCTestCase {

    private let viewportSize = CGSize(width: 800, height: 600)

    func test_identityRoundTrip_returnsSamePoint() {
        let vp = Viewport()
        let layout = SIMD2<Float>(120, 240)
        let screen = vp.screenFromLayout(layout, viewport: viewportSize)
        let back   = vp.layoutFromScreen(screen, viewport: viewportSize)
        XCTAssertEqual(back.x, layout.x, accuracy: 0.01)
        XCTAssertEqual(back.y, layout.y, accuracy: 0.01)
    }

    func test_zoomRoundTrip_returnsSamePoint() {
        let vp = Viewport()
        vp.scale = 2.4
        vp.offset = CGPoint(x: 50, y: -30)
        let layout = SIMD2<Float>(120, 240)
        let screen = vp.screenFromLayout(layout, viewport: viewportSize)
        let back   = vp.layoutFromScreen(screen, viewport: viewportSize)
        XCTAssertEqual(back.x, layout.x, accuracy: 0.01)
        XCTAssertEqual(back.y, layout.y, accuracy: 0.01)
    }

    func test_zoomAroundAnchor_keepsAnchorScreenPointStable() {
        let vp = Viewport()
        let anchor = CGPoint(x: 100, y: 200)
        let layoutBefore = vp.layoutFromScreen(anchor, viewport: viewportSize)
        vp.zoom(by: 1.5, around: anchor, in: viewportSize)
        let layoutAfter = vp.layoutFromScreen(anchor, viewport: viewportSize)
        XCTAssertEqual(layoutBefore.x, layoutAfter.x, accuracy: 0.5)
        XCTAssertEqual(layoutBefore.y, layoutAfter.y, accuracy: 0.5)
    }

    func test_zoomClamps_toMaxScale() {
        let vp = Viewport()
        vp.zoom(by: 100, around: CGPoint(x: 400, y: 300), in: viewportSize)
        XCTAssertEqual(vp.scale, 4.0, accuracy: 1e-6)
    }

    func test_zoomClamps_toMinScale() {
        let vp = Viewport()
        vp.zoom(by: 0.001, around: CGPoint(x: 400, y: 300), in: viewportSize)
        XCTAssertEqual(vp.scale, 0.2, accuracy: 1e-6)
    }

    func test_fit_centersPositions() {
        let vp = Viewport()
        let positions: [SIMD2<Float>] = [
            SIMD2(-100, -100), SIMD2(100, 100)
        ]
        vp.fit(positions: positions, viewport: viewportSize, padding: 60)
        let center = vp.screenFromLayout(SIMD2(0, 0), viewport: viewportSize)
        XCTAssertEqual(center.x, 400, accuracy: 0.5)
        XCTAssertEqual(center.y, 300, accuracy: 0.5)
    }
}
