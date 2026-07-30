// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import simd

/// Per-node instance attributes. Layout MUST match `NodeInstance` in
/// Shaders.metal (Swift uses default struct layout — keep field order
/// identical and use SIMD types so alignment matches Metal's `[[stage_in]]`).
struct NodeInstance {
    var position: SIMD2<Float>   // layout space
    var radius:   Float          // layout-space radius (sqrt-degree scaled)
    var alpha:    Float          // 0…1 — base alpha (focus dimming applied in fragment via uniforms)
    var colorTier: Float         // 0 = idle leaf, 1 = idle hub, 2 = focus, 3 = neighbour, 4 = dimmed
}

/// Per-edge instance. Endpoints are layout-space.
struct EdgeInstance {
    var from:  SIMD2<Float>
    var to:    SIMD2<Float>
    var alpha: Float
    var isFocusEdge: Float      // 0 or 1 — purple if 1
}

/// View → clip-space transform uniforms. `origin` is the layout-origin
/// expressed in screen pixels (= viewport-centre + offset); `scale` is
/// layout points → screen points.
struct ViewportUniforms {
    var origin:    SIMD2<Float>
    var scale:     Float
    /// Viewport size in points. Metal NDC is [-1, 1] regardless of the
    /// drawable's underlying pixel count, so points work end-to-end and
    /// the shader's radius clamp [1.2, 60] reads as points.
    var viewportSize: SIMD2<Float>
    /// 0…1 reveal interpolation between viewport centre and final position.
    var revealProgress: Float
    /// Global multiplier on edge alpha; ramps with reveal phase 3.
    var edgesOpacity:   Float
}
