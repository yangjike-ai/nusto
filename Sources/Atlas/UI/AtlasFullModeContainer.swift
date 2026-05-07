// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Hosts AtlasFullMode as a bottom drawer:
/// - Full window width, only the top has a 64pt strip showing through
/// - Subtle black scrim across the strip that dismisses on tap
/// - 12pt rounded corners on the top edges; bottom edges are flush
/// - Slides up from the bottom on open and down on close (move + opacity)
/// - Background follows the user's `windowOpacity` slider so the same
///   translucent + CGS-blurred desktop visible through the main window
///   is visible through the panel as well
struct AtlasFullModeContainer: View {
    @Binding var isPresented: Bool
    @ObservedObject var store: MemoryStore
    let reduceMotion: Bool
    let onClose: () -> Void

    private static let topInset: CGFloat = 64
    private static let cornerRadius: CGFloat = 12

    var body: some View {
        ZStack(alignment: .bottom) {
            if isPresented {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .onTapGesture { onClose() }
                    .transition(.opacity)
                    .zIndex(0)

                AtlasFullMode(
                    store: store,
                    reduceMotion: reduceMotion,
                    onClose: onClose
                )
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: Self.cornerRadius,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: Self.cornerRadius,
                        style: .continuous
                    )
                )
                .overlay(
                    UnevenRoundedRectangle(
                        topLeadingRadius: Self.cornerRadius,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: Self.cornerRadius,
                        style: .continuous
                    )
                    .strokeBorder(Palette.cyan.opacity(0.18), lineWidth: 1)
                )
                .padding(.top, Self.topInset)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(1)
            }
        }
        .animation(
            nustoAnimation(.nustoModal, reduceMotion: reduceMotion),
            value: isPresented
        )
    }
}
