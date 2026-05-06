// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Generic wrapper for centered modal panels with a dim scrim.
///
/// Renders nothing when `isPresented` is false. When true, layers a 0.4
/// alpha black scrim under the content; both fade together driven by
/// `.nustoModal` (or instantaneous when `reduceMotion` is on).
///
/// `onScrimTap` is invoked when the user clicks the scrim. The closure
/// is responsible for setting `isPresented = false` plus any related
/// cleanup (e.g. `paletteHost.reset()`). Pass `nil` to disable
/// click-outside-to-dismiss.
struct ModalScrim<Content: View>: View {
    @Binding var isPresented: Bool
    let reduceMotion: Bool
    let onScrimTap: (() -> Void)?
    @ViewBuilder let content: () -> Content

    init(
        isPresented: Binding<Bool>,
        reduceMotion: Bool,
        onScrimTap: (() -> Void)?,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self._isPresented = isPresented
        self.reduceMotion = reduceMotion
        self.onScrimTap = onScrimTap
        self.content = content
    }

    var body: some View {
        ZStack {
            if isPresented {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture { onScrimTap?() }
                    .transition(.opacity)
                    .zIndex(0)
                content()
                    .transition(.nustoModal)
                    .zIndex(1)
            }
        }
        .animation(
            nustoAnimation(.nustoModal, reduceMotion: reduceMotion),
            value: isPresented
        )
    }
}
