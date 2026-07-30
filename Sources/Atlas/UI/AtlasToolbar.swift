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

struct AtlasToolbar: View {
    @ObservedObject var store: MemoryStore
    @ObservedObject var filters: AtlasFilterState
    let onClose: () -> Void
    let onFit: () -> Void
    @FocusState private var searchFocused: Bool

    /// While `searchPending` is true, this drives the bouncing dots
    /// animation by phase-shifting opacities.
    @State private var dotPhase: Int = 0
    private let dotTimer = Timer.publish(every: 0.15, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 14) {
            CloseButton(action: onClose)

            Text(String(localized: "atlas.toolbar.title"))
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.purpleClaude)
                .tracking(LetterSpacing.bigLabel)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(Palette.subtleText)
                TextField(String(localized: "atlas.toolbar.search.placeholder"), text: $filters.searchText)
                    .textFieldStyle(.plain)
                    .font(Typography.body)
                    .focused($searchFocused)
                searchHint
                if !filters.searchText.isEmpty {
                    Button {
                        filters.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(Palette.subtleText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.white.opacity(0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(searchFocused
                                ? Palette.cyan.opacity(0.6)
                                : Color.clear, lineWidth: 1)
                    )
            )
            .frame(maxWidth: 360)

            Spacer()

            FitButton(onTap: onFit)
            RefreshButton(isScanning: store.isScanning) {
                Task { await store.refresh() }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        // Toolbar background is intentionally near-zero so the Atlas
        // backdrop (which carries the windowOpacity tint + CGS blur) is
        // what reads through. Only the bottom hairline separates the
        // toolbar from the graph area.
        .background(Color.black.opacity(0.05))
        .overlay(
            Rectangle().fill(Palette.cyan.opacity(0.3)).frame(height: 1),
            alignment: .bottom
        )
        .background(
            // ⌘F focuses the search field. Hidden button binds the keyboard
            // shortcut without consuming layout space.
            Button("") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
        )
        .onReceive(dotTimer) { _ in
            if filters.searchPending { dotPhase = (dotPhase + 1) % 3 }
        }
    }

    /// Right-side hint inside the search field. Empty query = nothing;
    /// pending = three bouncing dots; resolved = "· N matches" tinted
    /// cyan (>0) or red (0).
    @ViewBuilder
    private var searchHint: some View {
        if filters.searchText.isEmpty {
            EmptyView()
        } else if filters.searchPending {
            HStack(spacing: 2) {
                Text("·").foregroundColor(Palette.subtleText)
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .fill(Palette.cyan)
                        .frame(width: 3, height: 3)
                        .opacity(i == dotPhase ? 1.0 : 0.35)
                        .offset(y: i == dotPhase ? -1.5 : 0)
                }
            }
            .font(Typography.tag)
        } else if let n = filters.searchHitCount {
            Text(String(
                format: String(localized: n == 1
                               ? "atlas.toolbar.searchHit.one"
                               : "atlas.toolbar.searchHit.many"),
                n
            ))
                .font(Typography.tag)
                .foregroundColor(n > 0 ? Palette.cyan : Color(red: 1.0, green: 0.45, blue: 0.45))
        }
    }
}

/// Refresh trigger at the right end of the Atlas toolbar (position R-A
/// from the design review). Tapping it re-runs `MemoryStore.refresh()`,
/// which re-scans every memory source and rebuilds nodes/edges. While
/// `isScanning` is true the icon spins continuously off a TimelineView
/// so the rotation lifecycle matches the scan lifecycle exactly — no
/// `withAnimation` repeatForever to babysit, no leaked state between
/// scans, and Reduce-Motion just freezes the icon.
private struct RefreshButton: View {
    let isScanning: Bool
    let onTap: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isScanning)) { ctx in
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(isHovered
                        ? Palette.cyan
                        : Palette.cyan.opacity(0.7))
                    .rotationEffect(.degrees(spinAngle(at: ctx.date)))
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isHovered
                                ? Palette.cyan.opacity(0.12)
                                : Palette.cyan.opacity(0.05))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Palette.cyan.opacity(isHovered ? 0.4 : 0.2),
                                          lineWidth: 1)
                    )
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(isScanning
              ? String(localized: "atlas.toolbar.refresh.scanning")
              : String(localized: "atlas.toolbar.refresh.idle"))
        .disabled(isScanning)
    }

    /// 1.5 revolutions per second while scanning; held at zero otherwise.
    /// Computed off the wall clock so successive scans pick up where the
    /// last one left off (no visual snap-back to 0° between scans).
    private func spinAngle(at date: Date) -> Double {
        guard isScanning else { return 0 }
        return (date.timeIntervalSinceReferenceDate * 540)
            .truncatingRemainder(dividingBy: 360)
    }
}

/// 28×28 ✕ button used to close Atlas Full Mode. Idle state is muted
/// white; hover lights up red so the user knows it's destructive (i.e.
/// will dismiss the panel).
private struct CloseButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(isHovered
                    ? Color.red.opacity(0.9)
                    : Palette.subtleText)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered
                            ? Color.red.opacity(0.18)
                            : Color.white.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isHovered
                            ? Color.red.opacity(0.5)
                            : Color.clear,
                            lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(String(localized: "atlas.toolbar.close.tooltip"))
    }
}

/// "Fit to view" — recentres and re-scales the graph to the current
/// node bbox. Same visual idiom as RefreshButton / CloseButton.
private struct FitButton: View {
    let onTap: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            Image(systemName: "viewfinder")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(isHovered ? Palette.cyan : Palette.cyan.opacity(0.7))
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered
                            ? Palette.cyan.opacity(0.12)
                            : Palette.cyan.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Palette.cyan.opacity(isHovered ? 0.4 : 0.2),
                                      lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(String(localized: "atlas.toolbar.fit.tooltip"))
        .keyboardShortcut("0", modifiers: .command)
    }
}
