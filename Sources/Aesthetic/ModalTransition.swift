// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

extension Animation {
    /// 0.16s easeInOut. For tiny inline swaps (status pills, capsules,
    /// rename fields, single-line content). Faster than `.nustoBar` so
    /// micro-changes don't feel laggy.
    static let nustoInline: Animation = .easeInOut(duration: 0.16)

    /// 0.22s cubic-bezier(.32, .72, 0, 1). Same curve as `.nustoBar`
    /// with a different semantic name — used at modal scrim sites so
    /// call sites read clearly.
    static let nustoModal: Animation =
        .timingCurve(0.32, 0.72, 0, 1, duration: 0.22)
}

extension AnyTransition {
    /// Scale 1.05 → 1.0 + opacity. For centered modal panels.
    /// `AnyTransition` isn't Sendable in Swift 6 but the value here is
    /// an immutable singleton built at process start and read on the
    /// main actor — same pattern as `.nustoBar`.
    nonisolated(unsafe) static let nustoModal: AnyTransition =
        .scale(scale: 1.05).combined(with: .opacity)
}

/// Returns the given animation, or nil when Reduce-Motion is on.
/// SwiftUI treats `.animation(nil, value: …)` as instantaneous.
func nustoAnimation(_ animation: Animation, reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : animation
}
