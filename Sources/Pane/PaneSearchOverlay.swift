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

/// Top-of-pane search bar. 32px tall, baseline 11px monospace. Right
/// side has a fixed 56-pt-wide status slot that rotates between match
/// counter, "No match", and a small spinner — pinned width avoids
/// layout shift when the result state changes.
struct PaneSearchOverlay: View {
    @ObservedObject var state: PaneSearchState
    let reduceMotion: Bool
    let onQueryChanged: (String) -> Void
    let onNext: () -> Void
    let onPrev: () -> Void
    let onClose: () -> Void
    let onToggleCase: () -> Void
    let onToggleRegex: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary)

            TextField(String(localized: "pane.search.placeholder"), text: $state.query)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .onChange(of: state.query) { new in onQueryChanged(new) }
                .onSubmit(onNext)

            statusSlot.frame(width: 56, alignment: .trailing)

            divider

            HStack(spacing: 6) {
                ToggleChip(label: "Aa", active: state.caseSensitive,
                           action: onToggleCase)
                ToggleChip(label: ".*", active: state.regex,
                           action: onToggleRegex)
            }

            divider

            HStack(spacing: 2) {
                Button(action: onPrev) {
                    Image(systemName: "chevron.up").font(.system(size: 10))
                }
                .buttonStyle(.plain)
                .frame(width: 22, height: 22)

                Button(action: onNext) {
                    Image(systemName: "chevron.down").font(.system(size: 10))
                }
                .buttonStyle(.plain)
                .frame(width: 22, height: 22)
            }
            .foregroundStyle(Color.secondary)

            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 10))
            }
            .buttonStyle(.plain)
            .frame(width: 22, height: 22)
            .foregroundStyle(Color.secondary)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(barBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
        }
    }

    @ViewBuilder private var statusSlot: some View {
        ZStack {
            if state.loading {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.7)
                    .transition(.opacity)
            } else {
                switch state.resultStatus {
                case .idle:
                    EmptyView()
                case .noMatch:
                    Text(String(localized: "pane.search.noMatch"))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color(red: 0.99, green: 0.65, blue: 0.65))
                        .transition(.opacity)
                case .results(let total, let current):
                    Text("\(current) / \(total)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.secondary)
                        .transition(.opacity)
                }
            }
        }
        .animation(
            nustoAnimation(.nustoBar, reduceMotion: reduceMotion),
            value: SearchStatusKey(state: state)
        )
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(width: 1, height: 14)
    }

    private var barBackground: some View {
        LinearGradient(
            colors: [
                Color(red: 0.06, green: 0.09, blue: 0.16),
                Color(red: 0.04, green: 0.07, blue: 0.13)
            ],
            startPoint: .top, endPoint: .bottom
        )
    }
}

private struct ToggleChip: View {
    let label: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10, design: .monospaced))
                .frame(width: 22, height: 22)
                .background(active ? Color(red: 0.07, green: 0.16, blue: 0.26)
                                   : Color.clear)
                .foregroundStyle(active ? Color(red: 0.4, green: 0.91, blue: 0.98)
                                        : Color.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
    }
}

/// Equatable key spanning loading + resultStatus so the status slot
/// animates on either the loading↔result swap or one of the result
/// sub-states changing.
private struct SearchStatusKey: Equatable {
    let loading: Bool
    let kind: Int
    let count: Int

    @MainActor
    init(state: PaneSearchState) {
        self.loading = state.loading
        switch state.resultStatus {
        case .idle:
            kind = 0; count = 0
        case .noMatch:
            kind = 1; count = 0
        case .results(let total, let current):
            kind = 2; count = total &* 100_000 &+ current
        }
    }
}
