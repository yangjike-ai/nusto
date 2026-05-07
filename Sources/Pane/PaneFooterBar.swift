// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI
import AppKit

/// Per-pane status strip rendered at the bottom of any leaf pane that's
/// detected as running an AI session. Hidden when no AI is detected (plain
/// shell panes don't show a footer).
///
/// Layout:  [chip]  Model · /effort  │  ~/path on branch*  CTX ████░ 41%
struct PaneFooterBar: View {
    let paneId: UUID

    @EnvironmentObject var appModel: AppModel
    @ObservedObject private var aiRegistry: PaneAIRegistry = .shared
    @StateObject private var gitInfo = GitInfo()
    @State private var commandHeld = false
    @State private var pathHovered = false

    var body: some View {
        if let kind = aiRegistry.aiKindByPaneId[paneId] {
            FooterRow(
                paneId: paneId,
                kind: kind,
                cwd: aiRegistry.aiCwdByPaneId[paneId],
                modelLabel: modelLabel(for: kind),
                store: appModel.contextStore(for: paneId),
                gitInfo: gitInfo,
                commandHeld: $commandHeld,
                pathHovered: $pathHovered
            )
            .transition(.opacity)
        }
    }

    /// "Opus 4.7" for claude, "gpt-5.5 · xhigh" for codex. Reads the
    /// pane's explicit model first, falls back to the registry's
    /// kind-specific default (seeded from config files / most-recent
    /// observed transcript model), then to `kind.displayName`. Defaults
    /// are read every render so a config-file change or a newly-seen
    /// transcript model propagates here without any cache invalidation.
    private func modelLabel(for kind: AIKind) -> String {
        let modelStr: String = {
            if let m = aiRegistry.aiModelByPaneId[paneId] {
                return Self.prettyModel(m)
            }
            switch kind {
            case .codex:
                return aiRegistry.codexDefaultModel.map(Self.prettyModel) ?? kind.displayName
            case .claudeCode:
                return aiRegistry.claudeDefaultModel.map(Self.prettyModel) ?? kind.displayName
            default:
                return kind.displayName
            }
        }()
        let effortStr: String? = {
            if let e = aiRegistry.aiEffortByPaneId[paneId] { return e }
            switch kind {
            case .codex: return aiRegistry.codexDefaultEffort
            case .claudeCode: return aiRegistry.claudeDefaultEffort
            default: return nil
            }
        }()
        if let e = effortStr, !e.isEmpty {
            return "\(modelStr) · \(e)"
        }
        return modelStr
    }

    /// `claude-opus-4-7` → `Opus 4.7`. Strips Anthropic / OpenAI prefixes.
    /// Unknown formats pass through unchanged.
    static func prettyModel(_ id: String) -> String {
        let trimmed: String
        if let r = id.range(of: "claude-") { trimmed = String(id[r.upperBound...]) }
        else if let r = id.range(of: "anthropic/") { trimmed = String(id[r.upperBound...]) }
        else { trimmed = id }
        let parts = trimmed.split(separator: "-").map(String.init)
        guard let family = parts.first else { return id }
        let cap = family.prefix(1).uppercased() + family.dropFirst()
        let version = parts.dropFirst().joined(separator: ".")
        return version.isEmpty ? cap : "\(cap) \(version)"
    }
}

private struct FooterRow: View {
    let paneId: UUID
    let kind: AIKind
    let cwd: String?
    let modelLabel: String
    @ObservedObject var store: ContextInventoryStore
    @ObservedObject var gitInfo: GitInfo
    @Binding var commandHeld: Bool
    @Binding var pathHovered: Bool
    @EnvironmentObject var appModel: AppModel
    @State private var isCtxPopoverOpen = false
    @State private var ctxHovered = false

    var body: some View {
        let snap = cwd.map { gitInfo.snapshot(for: $0) }

        HStack(spacing: 10) {
            chip
            if kind == .claudeCode {
                SubagentSlot(paneId: paneId)
            }
            Text(modelLabel)
                .font(.system(size: 11))
                .foregroundColor(Color(red: 207/255, green: 209/255, blue: 213/255))
                .lineLimit(1)

            Text("│").foregroundColor(Color(red: 58/255, green: 60/255, blue: 64/255))

            pathSegment(cwd: cwd, snap: snap)

            Spacer(minLength: 8)

            contextSegment
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(Color.black.opacity(0.40))
        .overlay(
            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 1),
            alignment: .top
        )
        .background(ModifierKeyMonitorView { commandHeld = $0.contains(.command) })
    }

    // MARK: - Chip

    @ViewBuilder
    private var chip: some View {
        ZStack {
            chipBackground
            Text(kind.shortLabel)
                .font(.system(size: 9, weight: .heavy, design: .monospaced))
                .foregroundColor(chipForeground)
                .tracking(0.04)
        }
        .frame(width: 22, height: 14)
    }

    @ViewBuilder
    private var chipBackground: some View {
        let r: CGFloat = 3
        switch kind {
        case .codex:
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .fill(LinearGradient(
                    colors: [
                        Color(red: 139/255, green: 108/255, blue: 255/255).opacity(0.55),
                        Color(red:  83/255, green: 136/255, blue: 232/255).opacity(0.55)
                    ],
                    startPoint: .top, endPoint: .bottom
                ))
                .overlay(
                    RoundedRectangle(cornerRadius: r, style: .continuous)
                        .strokeBorder(Color(red: 160/255, green: 140/255, blue: 255/255).opacity(0.20),
                                      lineWidth: 0.5)
                )
        default:
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .fill(chipFill)
        }
    }

    private var chipFill: Color {
        switch kind {
        case .claudeCode:  return Color(red: 217/255, green: 119/255, blue:  87/255).opacity(0.22)
        case .codex:       return .clear
        case .gemini:      return Color(red:  26/255, green: 115/255, blue: 232/255).opacity(0.22)
        case .cursorAgent: return Color.white.opacity(0.05)
        case .aider:       return Color(red: 122/255, green:  68/255, blue:  68/255).opacity(0.30)
        case .ghCopilot:   return Color(red: 155/255, green: 224/255, blue: 140/255).opacity(0.16)
        case .continueDev: return Color(red: 120/255, green:  88/255, blue: 245/255).opacity(0.22)
        }
    }

    private var chipForeground: Color {
        switch kind {
        case .claudeCode:  return Color(red: 255/255, green: 178/255, blue: 154/255)
        case .codex:       return .white
        case .gemini:      return Color(red: 125/255, green: 179/255, blue: 255/255)
        case .cursorAgent: return Color(red: 224/255, green: 224/255, blue: 224/255)
        case .aider:       return Color(red: 232/255, green: 154/255, blue: 138/255)
        case .ghCopilot:   return Color(red: 158/255, green: 227/255, blue: 125/255)
        case .continueDev: return Color(red: 180/255, green: 157/255, blue: 255/255)
        }
    }

    // MARK: - Path segment

    @ViewBuilder
    private func pathSegment(cwd: String?, snap: GitInfo.Snapshot?) -> some View {
        if let cwd {
            HStack(spacing: 4) {
                Text(homeRelative(cwd))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color(red: 207/255, green: 209/255, blue: 213/255))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .background(
                        Group {
                            if commandHeld && pathHovered {
                                Rectangle()
                                    .fill(Palette.cyan)
                                    .frame(height: 1)
                                    .offset(y: 8)
                            }
                        },
                        alignment: .bottom
                    )
                    .onHover { pathHovered = $0 }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if NSEvent.modifierFlags.contains(.command) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)])
                        }
                    }

                if let branch = snap?.branch, !branch.isEmpty {
                    Text("on")
                        .font(.system(size: 11))
                        .foregroundColor(Color(red: 90/255, green: 93/255, blue: 98/255))
                    HStack(spacing: 0) {
                        Text(branch)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(Color(red: 158/255, green: 227/255, blue: 125/255))
                        if snap?.isDirty == true {
                            Text("*")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(Color(red: 255/255, green: 209/255, blue: 102/255))
                        }
                    }
                }
            }
        }
    }

    private func homeRelative(_ path: String) -> String {
        let home = NSString(string: NSHomeDirectory()).expandingTildeInPath
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    // MARK: - Context segment

    @ViewBuilder
    private var contextSegment: some View {
        let pct = store.fillPercent
        let loading = store.isLoading
        let color = contextColor(for: pct)

        HStack(spacing: 6) {
            Text("CTX")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(Color(red: 106/255, green: 109/255, blue: 114/255))
                .tracking(1.0)

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(Color.white.opacity(0.06))
                    .frame(width: 84, height: 6)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                if loading {
                    ShimmerBar()
                        .frame(width: 84, height: 6)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                } else {
                    Rectangle()
                        .fill(color)
                        .frame(width: 84 * CGFloat(pct) / 100, height: 6)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }
            }

            Text(loading ? "—%" : "\(pct)%")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(loading ? .secondary : color)
                .frame(minWidth: 28, alignment: .trailing)

            if loading {
                PulsingDot()
                    .frame(width: 5, height: 5)
            } else {
                Text(isCtxPopoverOpen ? "▴" : "▾")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(Palette.cyan)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(ctxButtonFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(ctxButtonStroke, lineWidth: 1)
                )
        )
        .contentShape(Rectangle())
        .onHover { ctxHovered = $0 }
        .onTapGesture { isCtxPopoverOpen.toggle() }
        .popover(
            isPresented: $isCtxPopoverOpen,
            attachmentAnchor: .rect(.bounds),
            arrowEdge: .top
        ) {
            ContextPopoverContent(
                store: store,
                kind: kind,
                reduceMotion: appModel.settings.appearance.reduceMotion
            )
            .frame(width: 340)
        }
    }

    private var ctxButtonFill: Color {
        if isCtxPopoverOpen { return Palette.cyan.opacity(0.10) }
        if ctxHovered { return Palette.cyan.opacity(0.06) }
        return Color.clear
    }

    private var ctxButtonStroke: Color {
        if isCtxPopoverOpen { return Palette.cyan }
        if ctxHovered { return Palette.cyan.opacity(0.25) }
        return Color.clear
    }

    /// Threshold-banded color (calm/healthy/warn/hot/danger).
    private func contextColor(for percent: Int) -> Color {
        switch percent {
        case ..<30:  return Color(red: 108/255, green: 208/255, blue: 232/255)
        case ..<65:  return Color(red: 158/255, green: 227/255, blue: 125/255)
        case ..<80:  return Color(red: 255/255, green: 209/255, blue: 102/255)
        case ..<95:  return Color(red: 255/255, green: 161/255, blue:  74/255)
        default:     return Color(red: 255/255, green:  81/255, blue:  81/255)
        }
    }
}

/// Bridge from AppKit's NSEvent.modifierFlags monitoring into SwiftUI state.
private struct ModifierKeyMonitorView: NSViewRepresentable {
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

private struct ShimmerBar: View {
    @State private var phase: CGFloat = -1
    var body: some View {
        GeometryReader { geo in
            LinearGradient(
                gradient: Gradient(colors: [
                    Color.white.opacity(0.04),
                    Color.white.opacity(0.18),
                    Color.white.opacity(0.04)
                ]),
                startPoint: UnitPoint(x: phase, y: 0.5),
                endPoint:   UnitPoint(x: phase + 1.0, y: 0.5)
            )
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) {
                    phase = 2.0
                }
            }
        }
    }
}

private struct PulsingDot: View {
    @State private var on = false
    var body: some View {
        Circle()
            .fill(Palette.purpleClaude)
            .opacity(on ? 1.0 : 0.45)
            .scaleEffect(on ? 1.0 : 0.6)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                    on = true
                }
            }
    }
}

/// Outer wrapper observes the registry so that the first-time creation
/// of a per-pane `SubagentRunStore` triggers a re-render. The inner view
/// observes the store itself so subsequent run/result updates also
/// propagate.
private struct SubagentSlot: View {
    let paneId: UUID
    @ObservedObject var registry: PaneAIRegistry = .shared

    var body: some View {
        SubagentSlotInner(store: registry.subagentStore(for: paneId))
    }
}

private struct SubagentSlotInner: View {
    @ObservedObject var store: SubagentRunStore
    @State private var popoverOpen = false

    var body: some View {
        Group {
            if store.hasEverHadRuns {
                SubagentBadge(runningCount: store.runningCount,
                              totalCount: store.totalCount)
                    .onTapGesture { popoverOpen.toggle() }
                    .popover(
                        isPresented: $popoverOpen,
                        attachmentAnchor: .rect(.bounds),
                        arrowEdge: .top
                    ) {
                        SubagentPopoverContent(store: store)
                            .frame(width: 360)
                    }
            }
        }
    }
}
