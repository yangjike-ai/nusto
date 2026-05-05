// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Hosts AtlasFullMode as an inset modal:
/// - 28pt margin from window edges on all sides
/// - 0.55-alpha black scrim that dismisses on tap
/// - 12pt rounded corner with cyan-tinted border
/// - scale + opacity entry/exit driven by .nustoModal
struct AtlasFullModeContainer: View {
    @Binding var isPresented: Bool
    @ObservedObject var store: MemoryStore
    let reduceMotion: Bool
    let onClose: () -> Void

    private static let inset: CGFloat = 28
    private static let cornerRadius: CGFloat = 12

    var body: some View {
        ZStack {
            if isPresented {
                Color.black.opacity(0.55)
                    .ignoresSafeArea()
                    .onTapGesture { onClose() }
                    .transition(.opacity)
                    .zIndex(0)

                AtlasFullMode(
                    store: store,
                    reduceMotion: reduceMotion,
                    onClose: onClose
                )
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                        .strokeBorder(Palette.cyan.opacity(0.18), lineWidth: 1)
                )
                .padding(EdgeInsets(
                    top: Self.inset,
                    leading: Self.inset,
                    bottom: Self.inset,
                    trailing: Self.inset
                ))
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
