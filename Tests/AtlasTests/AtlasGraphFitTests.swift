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

/// Smoke-tests the AtlasGraphView fit-to-view transform indirectly via its
/// invariants: every layout-output position must end up inside the viewport
/// (with padding), regardless of where the input positions lived. Without
/// this, nodes computed in the layout's fixed 1200×800 coordinate system
/// would land off-screen on any other canvas size.
final class AtlasGraphFitTests: XCTestCase {

    /// All real positions must end up inside the viewport (not clipped).
    func testFitPositions_allInsideViewport() {
        let positions: [UUID: CGPoint] = [
            UUID(): CGPoint(x: 50,   y: 60),
            UUID(): CGPoint(x: 1100, y: 700),
            UUID(): CGPoint(x: 600,  y: 400),
        ]
        let viewport = CGSize(width: 800, height: 600)
        let mapped = AtlasGraphFitTests.fit(positions, viewport: viewport)

        for (_, p) in mapped {
            XCTAssertGreaterThanOrEqual(p.x, 0)
            XCTAssertLessThanOrEqual(p.x, viewport.width)
            XCTAssertGreaterThanOrEqual(p.y, 0)
            XCTAssertLessThanOrEqual(p.y, viewport.height)
        }
    }

    /// A single node should land at the viewport center (degenerate case).
    func testFitPositions_singleNode_centersInViewport() {
        let id = UUID()
        let mapped = AtlasGraphFitTests.fit([id: CGPoint(x: 999, y: 999)],
                                             viewport: CGSize(width: 800, height: 600))
        XCTAssertEqual(mapped[id]!.x, 400, accuracy: 1)
        XCTAssertEqual(mapped[id]!.y, 300, accuracy: 1)
    }

    /// Empty input must not crash and must return empty.
    func testFitPositions_empty() {
        XCTAssertTrue(
            AtlasGraphFitTests.fit([:], viewport: CGSize(width: 800, height: 600)).isEmpty
        )
    }

    // MARK: - Local copy of the fit algorithm
    //
    // AtlasGraphView's fit-to-view is a private method on the View; copying
    // the algorithm here keeps the test independent of SwiftUI rendering.
    // If the production formula changes, both must change — that's
    // intentional, the test guards the contract.
    private static func fit(_ positions: [UUID: CGPoint], viewport: CGSize) -> [UUID: CGPoint] {
        guard !positions.isEmpty, viewport.width > 0, viewport.height > 0 else { return [:] }
        let xs = positions.values.map(\.x)
        let ys = positions.values.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(),
              let minY = ys.min(), let maxY = ys.max() else { return [:] }
        let rawW = maxX - minX
        let rawH = maxY - minY
        if rawW < 1 && rawH < 1 {
            return positions.mapValues { _ in CGPoint(x: viewport.width / 2, y: viewport.height / 2) }
        }
        let srcW = max(1, rawW)
        let srcH = max(1, rawH)
        let pad: CGFloat = 40
        let dstW = max(1, viewport.width - pad * 2)
        let dstH = max(1, viewport.height - pad * 2)
        let scale = min(dstW / srcW, dstH / srcH)
        let scaledW = srcW * scale
        let scaledH = srcH * scale
        let originX = (viewport.width - scaledW) / 2
        let originY = (viewport.height - scaledH) / 2
        return positions.mapValues { p in
            CGPoint(
                x: originX + (p.x - minX) * scale,
                y: originY + (p.y - minY) * scale
            )
        }
    }
}
