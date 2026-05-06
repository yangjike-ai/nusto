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

private typealias CGSConnectionID = Int32

@_silgen_name("CGSDefaultConnectionForThread")
private func CGSDefaultConnectionForThread() -> CGSConnectionID

@_silgen_name("CGSSetWindowBackgroundBlurRadius")
private func CGSSetWindowBackgroundBlurRadius(
    _ con: CGSConnectionID,
    _ wnum: Int,
    _ radius: Int32
) -> Int32

/// Wrapper around the private CoreGraphics window-server call that every
/// macOS terminal (Terminal.app, iTerm2, Ghostty) uses to request real
/// frosted-glass blur of the desktop pixels behind a window. Public AppKit
/// has no equivalent; `NSVisualEffectView` is layer-local and cannot blur
/// what is behind the window.
///
/// Failure mode is benign: if the symbol or call ever stops working, the
/// content tint still renders correctly — only the blur disappears.
enum WindowBackgroundBlur {
    /// Applies the desktop-blur radius to `window`. Safe to call when the
    /// window is not yet on screen (`windowNumber <= 0`); the call is
    /// short-circuited and the caller is expected to re-apply once the
    /// window becomes key.
    @MainActor
    static func apply(to window: NSWindow, radius: Int) {
        guard window.windowNumber > 0 else { return }
        let conn = CGSDefaultConnectionForThread()
        let clamped = Int32(max(0, min(80, radius)))
        let result = CGSSetWindowBackgroundBlurRadius(conn, window.windowNumber, clamped)
        if result != 0 {
            NSLog("nusto: CGSSetWindowBackgroundBlurRadius returned \(result)")
        }
    }
}
