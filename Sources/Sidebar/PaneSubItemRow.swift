// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI
import AppKit

/// One pane sub-row under a workspace: type-specific glyph + leading-
/// ellipsis primary text. Plain click focuses the corresponding pane.
/// ⌘+click triggers a per-kind side effect:
/// - terminal (AI or plain): reveals cwd in Finder.
/// - browser: copies the URL to the system pasteboard.
struct PaneSubItemRow: View {
    let pane: Pane
    let aiKind: AIKind?
    let cwd: String?
    let isFocused: Bool
    let isBusy: Bool
    let hasAttention: Bool
    let reduceMotion: Bool
    var onFocus: () -> Void = {}
    /// Live drag-reorder hooks (vertical, ghostty-style — same pattern as
    /// the tab bar cells). Defaulted so rows stay constructible without
    /// reorder support; the sidebar's active-tab block always wires them.
    var isDragged: Bool = false
    var dragOffset: CGFloat = 0
    var onDragChanged: (CGFloat) -> Void = { _ in }
    var onDragEnded: (CGFloat) -> Void = { _ in }

    @State private var isHovered = false
    @State private var commandHeld = false
    @EnvironmentObject private var appModel: AppModel

    var body: some View {
        HStack(spacing: 7) {
            iconView
                .overlay(alignment: .topTrailing) {
                    if showsAttentionDot {
                        attentionDot
                            .transition(.opacity)
                    }
                }
                .animation(
                    nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
                    value: showsAttentionDot
                )
            Text(primaryText)
                .font(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.head)
                .foregroundColor(textColor)
                .frame(maxWidth: .infinity, alignment: .leading)
            statusGlyph
        }
        .padding(.leading, 28)
        .padding(.trailing, 12)
        .padding(.vertical, 3)
        .frame(height: 20)
        .background(rowBackground)
        .overlay(alignment: .leading) {
            ZStack(alignment: .leading) {
                if isHovered && commandHeld {
                    Rectangle()
                        .fill(Palette.cyan)
                        .frame(width: 2)
                        .padding(.leading, 0)
                        .transition(.opacity)
                }
            }
            .animation(
                nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
                value: isHovered && commandHeld
            )
        }
        .overlay(alignment: .bottom) {
            if isFocused {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: Palette.cyan.opacity(0.55), location: 0.25),
                        .init(color: Palette.cyan.opacity(0.55), location: 0.75),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(height: 1)
                .padding(.leading, 32)
                .padding(.trailing, 12)
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .offset(y: dragOffset)
        .zIndex(isDragged ? 1 : 0)
        .onHover { isHovered = $0 }
        .onModifierKeysChanged { commandHeld = $0.contains(.command) }
        .onTapGesture {
            // SwiftUI on macOS 13 doesn't expose tap-with-modifiers directly,
            // so we sample NSEvent's current modifier state at click time.
            // Tapping a pane row also confirms any in-flight title rename
            // elsewhere (click-away = commit).
            WorkspaceTabRenameVM.commitActive()
            if NSEvent.modifierFlags.contains(.command) {
                handleCommandClick()
            } else {
                onFocus()
            }
        }
        .help(helpText)
        .contextMenu {
            Button(String(localized: "sidebar.paneRow.focus")) {
                onFocus()
            }
            if let cwd, !cwd.isEmpty {
                Button(String(localized: "sidebar.paneRow.revealCwd")) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)])
                }
            }
            Button(String(localized: "sidebar.paneRow.rename")) {
                NotificationCenter.default.post(
                    name: .nustoRenamePane, object: nil,
                    userInfo: ["paneId": pane.id]
                )
            }
            Divider()
            Button(role: .destructive) {
                appModel.closePaneCascading(paneId: pane.id)
            } label: {
                Text(String(localized: "sidebar.paneRow.close"))
            }
        }
        // Live drag-reorder (ghostty-style): the row follows the cursor
        // and siblings slide aside. minimumDistance 4 keeps the tap
        // (incl. ⌘-click) and contextMenu above working — same gesture
        // coexistence as the tab bar cells. Translation is measured in
        // GLOBAL space: in .local a dragged view's own offset would feed
        // back into the measurement and oscillate.
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { value in
                    onDragChanged(value.translation.height)
                }
                .onEnded { value in
                    onDragEnded(value.translation.height)
                }
        )
    }

    // MARK: - Branches

    @ViewBuilder
    private var iconView: some View {
        switch (pane.kind, aiKind) {
        case (.terminal, .some(let kind)):
            AIIcon(kind: kind)
        case (.terminal, .none):
            TerminalGlyph()
                .stroke(style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                .foregroundColor(Palette.subtleText)
                .frame(width: 14, height: 14)
        case (.browser, _):
            BrowserGlyph()
                .stroke(style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                .foregroundColor(Palette.subtleText)
                .frame(width: 14, height: 14)
        }
    }

    private var primaryText: String {
        switch (pane.kind, aiKind) {
        case (.terminal, .some(let kind)):
            return displayPath ?? kind.displayName
        case (.terminal, .none):
            return displayPath ?? pane.title
        case (.browser, _):
            let raw = pane.browser?.url ?? ""
            if let host = URL(string: raw)?.host, !host.isEmpty {
                return host
            }
            return pane.title
        }
    }

    private var displayPath: String? {
        guard let cwd, !cwd.isEmpty else { return nil }
        let home = NSString(string: NSHomeDirectory()).expandingTildeInPath
        if cwd.hasPrefix(home) {
            return "~" + cwd.dropFirst(home.count)
        }
        return cwd
    }

    private var helpText: String {
        switch pane.kind {
        case .terminal:
            return cwd.map { "Click to focus pane · ⌘+click to reveal in Finder: \($0)" }
                ?? (aiKind?.displayName ?? "Terminal pane")
        case .browser:
            let url = pane.browser?.url ?? ""
            return url.isEmpty
                ? "Browser pane"
                : "Click to focus pane · ⌘+click to copy URL: \(url)"
        }
    }

    private func handleCommandClick() {
        switch pane.kind {
        case .terminal:
            guard let cwd, !cwd.isEmpty else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)])
        case .browser:
            guard let url = pane.browser?.url, !url.isEmpty else { return }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(url, forType: .string)
        }
    }

    /// Right-aligned slot. Off hover: busy spinner for AI panes,
    /// otherwise empty. On row hover: a close × that replaces it.
    /// Attention is a separate signal anchored on the icon corner
    /// (see `attentionDot`) so it's visible even when the cursor
    /// is parked on the row to close it.
    @ViewBuilder
    private var statusGlyph: some View {
        ZStack {
            if isHovered {
                closeButton
                    .transition(.opacity)
            } else if aiKind != nil, isBusy {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                    .tint(Palette.cyan)
                    .scaleEffect(0.6)
                    .frame(width: 12, height: 12)
                    .transition(.opacity)
            }
        }
        .frame(width: 14, height: 14)
        .animation(
            nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
            value: GlyphState(isBusy: isBusy, hasAttention: hasAttention, hasAI: aiKind != nil)
        )
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    private var closeButton: some View {
        CloseXButton {
            appModel.closePaneCascading(paneId: pane.id)
        }
    }

    /// Suppressed when the row is the focused pane — once the user is
    /// looking at it, the attention signal is redundant (and the registry's
    /// own focus-clears-attention path may not have caught up yet).
    private var showsAttentionDot: Bool {
        aiKind != nil && hasAttention && !isFocused
    }

    /// 5pt salmon dot anchored at the icon's top-right corner.
    /// Stroked with a thin dark outline so it stays legible against
    /// the AI chip backgrounds (claude salmon, gemini blue, etc.)
    /// without bleeding into them. Offset out of the icon's bbox
    /// just enough to read as a badge rather than an overpaint.
    private var attentionDot: some View {
        Circle()
            .fill(Color(red: 1.0, green: 0.32, blue: 0.32))
            .frame(width: 5, height: 5)
            .overlay(
                Circle()
                    .strokeBorder(Color.black.opacity(0.45), lineWidth: 0.5)
            )
            .offset(x: 2, y: -2)
    }

    private var textColor: Color {
        if isFocused {
            return Color(red: 232/255, green: 234/255, blue: 238/255)
        }
        if isHovered {
            return Color(red: 207/255, green: 209/255, blue: 213/255)
        }
        return Color(red: 140/255, green: 143/255, blue: 149/255)
    }

    @ViewBuilder
    private var rowBackground: some View {
        if isHovered && commandHeld {
            Rectangle().fill(Color(red: 108/255, green: 208/255, blue: 232/255).opacity(0.06))
        } else if isHovered {
            Rectangle().fill(Color.white.opacity(0.02))
        } else {
            Rectangle().fill(Color.clear)
        }
    }
}

private struct GlyphState: Equatable {
    let isBusy: Bool
    let hasAttention: Bool
    let hasAI: Bool
}

/// Hover-only close × shown in the trailing slot of `PaneSubItemRow`.
/// Outer row hover decides whether it renders at all; inner pointer
/// hover brightens the salmon glyph so the action target is unambiguous
/// when the cursor lands on it specifically.
private struct CloseXButton: View {
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text("×")
                .font(.system(size: 13, weight: .regular, design: .monospaced))
                .foregroundColor(salmon.opacity(hovering ? 1.0 : 0.75))
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(String(localized: "sidebar.paneRow.close"))
    }

    private var salmon: Color {
        Color(red: 247/255, green: 118/255, blue: 142/255)
    }
}

/// Modifier-key monitor used by `PaneSubItemRow`'s ⌘-click affordance.
extension View {
    @ViewBuilder
    func onModifierKeysChanged(_ handler: @escaping (NSEvent.ModifierFlags) -> Void) -> some View {
        self.background(
            ModifierKeyMonitor(onChange: handler)
        )
    }
}

private struct ModifierKeyMonitor: NSViewRepresentable {
    let onChange: (NSEvent.ModifierFlags) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = MonitorView()
        v.onChange = onChange
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? MonitorView)?.onChange = onChange
    }

    private final class MonitorView: NSView {
        var onChange: ((NSEvent.ModifierFlags) -> Void)?
        nonisolated(unsafe) private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
                    self?.onChange?(e.modifierFlags)
                    return e
                }
            } else if window == nil, let m = monitor {
                NSEvent.removeMonitor(m)
                monitor = nil
            }
        }

        deinit {
            if let m = monitor { NSEvent.removeMonitor(m) }
        }
    }
}
