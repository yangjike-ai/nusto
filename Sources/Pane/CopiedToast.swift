// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Small green pill that appears above a tappable footer element when
/// the user clicks to copy. Used by the path segment and branch chip.
/// Self-contained: parent flips `visible` to true, view animates in,
/// caller's task hides it after ~900ms.
struct CopiedToast: View {
    let message: String
    let visible: Bool
    let reduceMotion: Bool

    var body: some View {
        Text(message)
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(.white)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(red: 46/255, green: 160/255, blue: 67/255).opacity(0.95))
            )
            // The toast is rendered as an .overlay on a path/branch text
            // that may itself be narrowly truncated. Without fixedSize the
            // pill inherits that narrow width and shows "分支已..." instead
            // of the full message. fixedSize lets the pill use its
            // intrinsic width regardless of the parent's bounds.
            .fixedSize(horizontal: true, vertical: false)
            .opacity(visible ? 1 : 0)
            .offset(y: visible ? 0 : 4)
            .animation(
                reduceMotion
                    ? .easeInOut(duration: 0.12)
                    : .easeOut(duration: 0.18),
                value: visible
            )
            .allowsHitTesting(false)
    }
}
