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

struct DrawerCollapsedStrip: View {
    @ObservedObject var store: ContextInventoryStore
    let sourceLabel: String
    @Binding var activeTab: DrawerTab
    let onExpandRequested: () -> Void

    enum DrawerTab { case ctx, cache }

    var body: some View {
        HStack(spacing: 8) {
            sourcePill

            Image(systemName: "arrow.right")
                .foregroundColor(Palette.subtleText)

            tabPill(.ctx, label: "CTX", value: "\(store.fillPercent)%")
            tabPill(.cache, label: "CACHE", value: "\(cachePercent)%")

            ProgressBar(progress: Double(store.fillPercent) / 100.0)
                .frame(width: 60, height: 4)

            Text("~\(estTurnsLeft) turns")
                .font(Typography.tag)
                .foregroundColor(Palette.warning)

            Spacer()

            Text("[ ⌘⇧C · ▴ EXPAND ]")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .tracking(LetterSpacing.tag)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(
            LinearGradient(
                colors: [Palette.cyan.opacity(0.05), Color.clear],
                startPoint: .top, endPoint: .bottom
            )
        )
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Palette.cyan.opacity(0.25))
                .frame(height: 1)
        }
        .onTapGesture { onExpandRequested() }
    }

    private var sourcePill: some View {
        Text(sourceLabel)
            .font(Typography.tag)
            .foregroundColor(Palette.purpleClaude)
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(Palette.purpleClaude.opacity(0.3), lineWidth: 1)
            )
    }

    private func tabPill(_ tab: DrawerTab, label: String, value: String) -> some View {
        let active = activeTab == tab
        return HStack(spacing: 5) {
            Text(label)
                .font(Typography.tag)
                .foregroundColor(active ? Palette.cyan : Palette.foreground.opacity(0.7))
            Text(value)
                .font(Typography.body)
                .foregroundColor(active ? Palette.cyan : Palette.foreground)
        }
        .padding(.horizontal, 8)
        .frame(height: 18)
        .background(
            RoundedRectangle(cornerRadius: 2)
                .fill(active ? Palette.cyan.opacity(0.12) : Color.white.opacity(0.02))
                .overlay(
                    RoundedRectangle(cornerRadius: 2)
                        .strokeBorder(active ? Palette.cyan : Color.white.opacity(0.06), lineWidth: 1)
                )
        )
        .onTapGesture { activeTab = tab }
    }

    private var cachePercent: Int {
        guard store.totalTokens > 0 else { return 0 }
        return Int(Double(store.cachedTokens) / Double(store.totalTokens) * 100)
    }

    private var estTurnsLeft: Int {
        let remaining = store.contextWindowMax - store.totalTokens
        let avgPerTurn = max(8000, store.totalTokens / max(1, store.currentTurn + 1))
        return max(0, remaining / avgPerTurn)
    }
}

struct ProgressBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.white.opacity(0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .strokeBorder(Palette.cyan.opacity(0.15), lineWidth: 1)
                    )
                LinearGradient(
                    colors: [Palette.cyan, Palette.purpleClaude],
                    startPoint: .leading, endPoint: .trailing
                )
                .frame(width: geo.size.width * progress)
                .clipShape(RoundedRectangle(cornerRadius: 2))
            }
        }
    }
}
