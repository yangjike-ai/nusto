// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI
import AppKit

/// One AI session under a workspace tab: brand chip + leading-ellipsis
/// path. Plain click focuses the corresponding pane (and switches to that
/// workspace if needed). ⌘+click reveals the cwd in Finder.
/// Hover-with-⌘ adds a cyan affordance hint (the row otherwise just
/// brightens slightly).
struct AISubtitleRow: View {
    let kind: AIKind
    let cwd: String?
    let isBusy: Bool
    let hasAttention: Bool
    let reduceMotion: Bool
    /// Plain-click handler. Switches to the owning workspace and focuses
    /// the pane this subtitle represents.
    var onFocus: () -> Void = {}

    @State private var isHovered = false
    @State private var commandHeld = false

    var body: some View {
        HStack(spacing: 7) {
            AIIcon(kind: kind, hasAttention: hasAttention)
            Text(displayPath)
                .font(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.head)
                .foregroundColor(textColor)
                .frame(maxWidth: .infinity, alignment: .leading)
            statusGlyph
        }
        .padding(.leading, 30)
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
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onModifierKeysChanged { commandHeld = $0.contains(.command) }
        .onTapGesture {
            // SwiftUI on macOS 13 doesn't expose tap-with-modifiers directly,
            // so we sample NSEvent's current modifier state at click time.
            if NSEvent.modifierFlags.contains(.command) {
                revealInFinder()
            } else {
                onFocus()
            }
        }
        .help(cwd.map { "Click to focus pane · ⌘+click to reveal in Finder: \($0)" } ?? kind.displayName)
    }

    /// Right-aligned status indicator: a spinner while a task is running,
    /// a red dot when the pane finished a task while unfocused. Both
    /// states are mutually exclusive (busy → spinner; idle + attention
    /// → dot; idle + no attention → blank).
    @ViewBuilder
    private var statusGlyph: some View {
        ZStack {
            if isBusy {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                    .scaleEffect(0.6)
                    .frame(width: 12, height: 12)
                    .transition(.opacity)
            } else if hasAttention {
                Circle()
                    .fill(Color(red: 1.0, green: 0.32, blue: 0.32))
                    .frame(width: 6, height: 6)
                    .transition(.opacity)
            }
        }
        .animation(
            nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
            value: GlyphState(isBusy: isBusy, hasAttention: hasAttention)
        )
    }

    private var displayPath: String {
        guard let cwd, !cwd.isEmpty else { return kind.displayName }
        // Tilde-substitute: replace user home prefix so paths read nicer.
        let home = NSString(string: NSHomeDirectory()).expandingTildeInPath
        if cwd.hasPrefix(home) {
            return "~" + cwd.dropFirst(home.count)
        }
        return cwd
    }

    private var textColor: Color {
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

    private func revealInFinder() {
        guard let cwd, !cwd.isEmpty else { return }
        let url = URL(fileURLWithPath: cwd)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// Tri-state key for status glyph animation: SwiftUI's `value:` parameter
/// for `.animation(_:value:)` requires an Equatable; bools alone can't
/// distinguish the (busy, attention) combination.
private struct GlyphState: Equatable {
    let isBusy: Bool
    let hasAttention: Bool
}

/// Listens for modifier-key changes so the row can show / hide its
/// ⌘-click affordance live as the user holds and releases command. macOS
/// 14+ has native `.onModifierKeysChanged`; the polyfill below covers
/// macOS 13.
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
        // NSEvent monitor handle is non-Sendable but only ever touched on
        // the main thread; the deinit reads it once for cleanup.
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
