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
                modelString: modelString(for: kind),
                effortString: effortString(for: kind),
                kimiModels: aiRegistry.kimiModelOptions,
                kimiCurrentRaw: aiRegistry.aiModelByPaneId[paneId] ?? aiRegistry.kimiDefaultModel,
                store: appModel.contextStore(for: paneId),
                gitInfo: gitInfo,
                commandHeld: $commandHeld,
                pathHovered: $pathHovered
            )
            .transition(.opacity)
        }
    }

    private func modelString(for kind: AIKind) -> String {
        if let m = aiRegistry.aiModelByPaneId[paneId] {
            return Self.prettyModel(m)
        }
        switch kind {
        case .codex:      return aiRegistry.codexDefaultModel.map(Self.prettyModel) ?? kind.displayName
        case .claudeCode: return aiRegistry.claudeDefaultModel.map(Self.prettyModel) ?? kind.displayName
        case .kimi:       return aiRegistry.kimiDefaultModel.map(Self.prettyModel) ?? kind.displayName
        case .grok:       return String(localized: "grok.metadata.unavailable")
        default:          return kind.displayName
        }
    }

    private func effortString(for kind: AIKind) -> String? {
        let raw: String? = {
            if let e = aiRegistry.aiEffortByPaneId[paneId] { return e }
            switch kind {
            case .codex:      return aiRegistry.codexDefaultEffort
            case .claudeCode: return aiRegistry.claudeDefaultEffort
            case .kimi:       return aiRegistry.kimiDefaultEffort
            default:          return nil
            }
        }()
        return raw.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// `claude-opus-4-7` → `Opus 4.7`. Strips Anthropic / OpenAI prefixes.
    /// Unknown formats pass through unchanged.
    static func prettyModel(_ id: String) -> String {
        let trimmed: String
        if let r = id.range(of: "claude-") { trimmed = String(id[r.upperBound...]) }
        else if let r = id.range(of: "anthropic/") { trimmed = String(id[r.upperBound...]) }
        else if let r = id.range(of: "kimi-code/") { trimmed = String(id[r.upperBound...]) }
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
    let modelString: String
    let effortString: String?
    /// Kimi model catalog + current model raw id/alias — only populated
    /// for kimi panes; drives the switcher popovers.
    let kimiModels: [String: KimiConfigReader.ModelInfo]
    let kimiCurrentRaw: String?
    @ObservedObject var store: ContextInventoryStore
    @ObservedObject var gitInfo: GitInfo
    @Binding var commandHeld: Bool
    @Binding var pathHovered: Bool
    @EnvironmentObject var appModel: AppModel
    @State private var isCtxPopoverOpen = false
    @State private var ctxHovered = false
    @State private var isModelPopoverOpen = false
    @State private var isEffortPopoverOpen = false
    @State private var pathToastVisible = false
    @State private var branchToastVisible = false
    @State private var pathToastTask: Task<Void, Never>?
    @State private var branchToastTask: Task<Void, Never>?

    var body: some View {
        let snap = cwd.map { gitInfo.snapshot(for: $0) }

        // Width-aware layout: at narrow pane widths the model/effort
        // labels collapse cleanly together with their divider, so we
        // never end up rendering a lone "·" or "│" next to an empty
        // truncated label. The path, CTX bar, and binding button are
        // preserved across breakpoints (they carry the most info).
        GeometryReader { geo in
            let showsModelSegment = geo.size.width >= 360
            let showsPath = geo.size.width >= 220

            HStack(spacing: 10) {
                chip
                if kind == .claudeCode || kind == .kimi {
                    SubagentSlot(paneId: paneId)
                }
                if showsModelSegment {
                    modelEffortSegment
                    Text("│").foregroundColor(Color(red: 58/255, green: 60/255, blue: 64/255))
                }

                if showsPath {
                    pathSegment(cwd: cwd, snap: snap)
                }

                Spacer(minLength: 0)

                contextSegment

                if FeatureFlags.browserPane {
                    Text("│").foregroundColor(Color(red: 58/255, green: 60/255, blue: 64/255))

                    BrowserBindingButton(
                        paneId: paneId,
                        sessionId: PaneAIRegistry.shared.aiSessionId(for: paneId) ?? paneId
                    )
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 24)
        .background(Color.black.opacity(0.40))
        .overlay(
            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 1),
            alignment: .top
        )
        .background(ModifierKeyMonitorView { commandHeld = $0.contains(.command) })
        .onChange(of: isModelPopoverOpen) { new in
            if new { isEffortPopoverOpen = false }
        }
        .onChange(of: isEffortPopoverOpen) { new in
            if new { isModelPopoverOpen = false }
        }
    }

    @ViewBuilder
    private var modelEffortSegment: some View {
        if kind == .claudeCode {
            ModelLabelButton(
                label: modelString,
                isOpen: $isModelPopoverOpen,
                onPick: pickModel,
                currentAlias: detectedModelAlias(modelString)
            )
            if let effort = effortString,
               ModelOptions.effortSupport(for: modelString) != .none {
                Text("·")
                    .foregroundColor(.secondary)
                EffortLabelButton(
                    label: effort,
                    isOpen: $isEffortPopoverOpen,
                    onPick: pickEffort,
                    currentLevel: effort,
                    currentModelLabel: modelString
                )
            }
        } else if kind == .kimi, !kimiModels.isEmpty {
            KimiModelLabelButton(
                label: modelString,
                isOpen: $isModelPopoverOpen,
                models: kimiModels,
                currentRaw: kimiCurrentRaw,
                onPick: pickKimiModel
            )
            let efforts = KimiModelSwitcher.effortOptions(currentRaw: kimiCurrentRaw, in: kimiModels)
            if let effort = effortString, !efforts.isEmpty {
                Text("·")
                    .foregroundColor(.secondary)
                KimiEffortLabelButton(
                    label: effort,
                    isOpen: $isEffortPopoverOpen,
                    efforts: efforts,
                    defaultEffort: KimiModelSwitcher.currentInfo(
                        currentRaw: kimiCurrentRaw, in: kimiModels
                    )?.defaultEffort,
                    currentModelLabel: modelString,
                    onPick: pickKimiEffort
                )
            }
        } else {
            Text(combinedLabel(modelString, effortString))
                .font(.system(size: 11))
                .foregroundColor(Color(red: 207/255, green: 209/255, blue: 213/255))
                .lineLimit(1)
                .help(kind == .codex ? "Click-to-switch is not yet supported for Codex" : "")
        }
    }

    // MARK: - Model / effort helpers

    private func pickModel(_ alias: String) {
        isModelPopoverOpen = false
        injectCommand("/model \(alias)")
    }

    private func pickEffort(_ level: String) {
        isEffortPopoverOpen = false
        injectCommand("/effort \(level)")
    }

    private func pickKimiModel(_ alias: String) {
        isModelPopoverOpen = false
        // `/model <alias>` opens kimi's picker pre-focused on the alias
        // (verified in the binary's handleModelCommand), so the switch
        // needs a second Enter to confirm.
        injectKimiCommand(KimiModelSwitcher.modelSwitchCommand(alias: alias), confirmPicker: true)
    }

    private func pickKimiEffort(_ level: String) {
        isEffortPopoverOpen = false
        injectKimiCommand(KimiModelSwitcher.effortSwitchCommand(level: level), confirmPicker: false)
    }

    private func injectKimiCommand(_ s: String, confirmPicker: Bool) {
        let view = PaneTerminalRegistry.shared.view(for: paneId)
        view?.injectRemoteInput(.text(s))
        view?.injectRemoteInput(.action(.enter))
        if confirmPicker {
            view?.injectRemoteInput(.action(.enter))
        }
    }

    private func injectCommand(_ s: String) {
        let view = PaneTerminalRegistry.shared.view(for: paneId)
        view?.injectRemoteInput(.text(s))
        view?.injectRemoteInput(.action(.enter))
    }

    private func detectedModelAlias(_ pretty: String) -> String? {
        let lower = pretty.lowercased()
        if lower.contains("opus 4.7") { return "opus" }
        if lower.contains("opus")     { return "opus" }
        if lower.contains("sonnet")   { return "sonnet" }
        if lower.contains("haiku")    { return "haiku" }
        return nil
    }

    private func combinedLabel(_ model: String, _ effort: String?) -> String {
        if let e = effort, !e.isEmpty { return "\(model) · \(e)" }
        return model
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
                .overlay {
                    if kind == .grok {
                        RoundedRectangle(cornerRadius: r, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
                    }
                }
        }
    }

    private var chipFill: Color {
        switch kind {
        case .claudeCode:  return Color(red: 217/255, green: 119/255, blue:  87/255).opacity(0.22)
        case .codex:       return .clear
        case .kimi:        return Color.white.opacity(0.05)
        case .grok:        return Color(red: 7/255, green: 20/255, blue: 43/255).opacity(0.78)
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
        case .kimi:        return .white
        case .grok:        return Color(red: 236/255, green: 245/255, blue: 255/255)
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
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(pathHovered ? Color.white.opacity(0.06) : Color.clear)
                    )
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
                    .overlay(alignment: .top) {
                        CopiedToast(
                            message: String(localized: "pane.footer.toast.pathCopied"),
                            visible: pathToastVisible,
                            reduceMotion: appModel.settings.appearance.reduceMotion
                        )
                        .offset(y: -22)
                    }
                    .onHover { pathHovered = $0 }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if NSEvent.modifierFlags.contains(.command) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)])
                        } else {
                            copyToPasteboard(cwd)
                            triggerPathToast()
                        }
                    }

                if let snap, snap.isRepo, !(snap.branch ?? "").isEmpty {
                    Text(String(localized: "pane.footer.on"))
                        .font(.system(size: 11))
                        .foregroundColor(Color(red: 90/255, green: 93/255, blue: 98/255))
                    BranchChip(snap: snap) { name in
                        copyToPasteboard(name)
                        triggerBranchToast()
                    }
                    .overlay(alignment: .top) {
                        CopiedToast(
                            message: String(localized: "pane.footer.toast.branchCopied"),
                            visible: branchToastVisible,
                            reduceMotion: appModel.settings.appearance.reduceMotion
                        )
                        .offset(y: -22)
                    }
                }
            }
        }
    }

    private func copyToPasteboard(_ s: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
    }

    private func triggerPathToast() {
        pathToastTask?.cancel()
        pathToastVisible = true
        pathToastTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 900_000_000)
            } catch {
                return  // cancelled by a fresh click; don't hide the new toast
            }
            pathToastVisible = false
        }
    }

    private func triggerBranchToast() {
        branchToastTask?.cancel()
        branchToastVisible = true
        branchToastTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 900_000_000)
            } catch {
                return
            }
            branchToastVisible = false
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
        let stale = store.isStale && !loading
        let color = contextColor(for: pct)
        let grokUnavailable = kind == .grok
            && !loading
            && store.allItems.isEmpty
            && store.totalTokens == 0

        HStack(spacing: 6) {
            Text("CTX")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(Color(red: 106/255, green: 109/255, blue: 114/255))
                .tracking(1.0)

            if grokUnavailable {
                Text("—")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Palette.subtleText)
                    .frame(width: 118, alignment: .trailing)
            } else {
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
            }

            if loading {
                PulsingDot()
                    .frame(width: 5, height: 5)
            } else if stale {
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
        .accessibilityLabel(
            grokUnavailable
                ? String(localized: "grok.context.unavailable.title")
                : "CTX \(loading ? "—" : "\(pct)%")"
        )
        .onHover { ctxHovered = $0 }
        .onTapGesture { isCtxPopoverOpen.toggle() }
        .popover(
            isPresented: $isCtxPopoverOpen,
            attachmentAnchor: .rect(.bounds),
            arrowEdge: .top
        ) {
            CtxPopoverHost(
                store: store,
                kind: kind,
                reduceMotion: appModel.settings.appearance.reduceMotion
            )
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

private struct ModelLabelButton: View {
    let label: String
    @Binding var isOpen: Bool
    let onPick: (String) -> Void
    let currentAlias: String?
    @State private var hovering = false

    var body: some View {
        Button { isOpen.toggle() } label: {
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(Color(red: 207/255, green: 209/255, blue: 213/255))
                .underline(hovering, pattern: .dash, color:
                    Color(red: 168/255, green: 191/255, blue: 238/255))
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .popover(isPresented: $isOpen, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
            ModelPopoverContent(currentAlias: currentAlias, onPick: onPick)
        }
    }
}

private struct EffortLabelButton: View {
    let label: String
    @Binding var isOpen: Bool
    let onPick: (String) -> Void
    let currentLevel: String?
    let currentModelLabel: String?
    @State private var hovering = false

    var body: some View {
        Button { isOpen.toggle() } label: {
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(Palette.purpleClaude.opacity(0.85))
                .underline(hovering, pattern: .dash, color: Palette.purpleClaude)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .popover(isPresented: $isOpen, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
            EffortPopoverContent(
                currentLevel: currentLevel,
                currentModelLabel: currentModelLabel,
                onPick: onPick
            )
        }
    }
}

/// Wrapper that defers showing the popover content for one runloop so
/// SwiftUI can apply the slide-up transition. Without this dance, the
/// content appears at its identity offset before the animation starts.
private struct CtxPopoverHost: View {
    @ObservedObject var store: ContextInventoryStore
    let kind: AIKind
    let reduceMotion: Bool

    @State private var presented = false

    var body: some View {
        Group {
            if presented {
                ContextPopoverContent(
                    store: store,
                    kind: kind,
                    reduceMotion: reduceMotion
                )
            }
        }
        .animation(
            reduceMotion
                ? .easeInOut(duration: 0.12)
                : .nustoPopoverOpen,
            value: presented
        )
        .onAppear {
            // One runloop hop so the asymmetric transition activates;
            // SwiftUI needs `presented` to flip from false→true after
            // the host has appeared, otherwise the insertion side of
            // the transition has no edge to drive.
            DispatchQueue.main.async { presented = true }
        }
    }
}
