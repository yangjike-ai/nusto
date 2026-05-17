// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// Shared timing for everything that moves during a tab switch:
/// spot slide, spot corner morph, pane card corner morph, skirt opacity,
/// tab text colour. Driving them off one curve is what makes the
/// transition read as ONE motion (spec F2.26–F2.28).
enum WorkspaceTabBarAnimation {

    static let controlPoints: (Double, Double, Double, Double) = (0.55, 0.05, 0.25, 1.0)
    static let duration: TimeInterval = 0.18

    static var standard: Animation {
        .timingCurve(
            controlPoints.0,
            controlPoints.1,
            controlPoints.2,
            controlPoints.3,
            duration: duration
        )
    }
}
