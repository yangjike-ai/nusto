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

import SwiftUI

/// Apple-style bar appear/disappear transition used by every overlay bar
/// in nusto (search bar, child-exited bar, progress line, copy-mode
/// label). Combined height + opacity slide via the cubic-bezier curve
/// `(0.32, 0.72, 0, 1)` — same shape SwiftUI 5+ surfaces as `.smooth`.
///
/// Usage:
/// ```
/// if showBar {
///     MyBar().transition(.nustoBar)
/// }
/// ```
/// Apply at the state-change site:
/// ```
/// .animation(.nustoBar, value: showBar)
/// ```
// `AnyTransition` isn't Sendable in Swift 6, but the value here is an
// immutable singleton constructed at process start and read from SwiftUI
// bodies (always on the main actor). `nonisolated(unsafe)` silences the
// strict-concurrency check without pulling it under @MainActor — that
// would force every call site into async context for no real benefit.
// `Animation` IS Sendable so it doesn't need the marker.

extension AnyTransition {
    nonisolated(unsafe) static let nustoBar: AnyTransition = .move(edge: .top)
        .combined(with: .opacity)
}

extension Animation {
    static let nustoBar: Animation = .timingCurve(0.32, 0.72, 0, 1, duration: 0.22)
}
