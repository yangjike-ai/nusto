// Sources/Pane/ModelSwitcher/KimiModelSwitcher.swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Model/effort switcher surface for kimi panes — the kimi analog of
/// `ModelOptions` + `ModelPopoverContent` / `EffortPopoverContent`.
///
/// Unlike claude's static alias list, the kimi catalog is read live from
/// the `[models."<id>"]` sections of `~/.kimi-code/config.toml` (via
/// `KimiConfigReader`, seeded into `PaneAIRegistry.kimiModelOptions`) —
/// nothing about kimi's models is hardcoded here.
///
/// Slash-command surface, verified against the installed kimi binary's
/// command handlers (the docs list `/model`:
/// https://www.kimi.com/code/docs/en/kimi-code-cli/reference/slash-commands.html;
/// `/effort`, alias `/thinking`, exists in the binary but is not yet in
/// the published docs):
/// - `/effort <level>` — `handleEffortCommand` validates the level
///   against the current model's `support_efforts` and calls
///   `performModelSwitch` immediately. Single Enter suffices.
/// - `/model <alias>` — `handleModelCommand` validates the alias against
///   the configured models, then opens the model picker pre-focused on
///   it; a second Enter confirms the selection.
enum KimiModelSwitcher {

    /// Aliases in stable display order.
    static func sortedAliases(_ models: [String: KimiConfigReader.ModelInfo]) -> [String] {
        models.keys.sorted()
    }

    /// `currentRaw` is whichever signal the footer has: the wire-observed
    /// model (short id "k3" or alias) or the config's `default_model`
    /// (alias). Match both forms.
    static func isCurrent(
        alias: String,
        info: KimiConfigReader.ModelInfo,
        currentRaw: String?
    ) -> Bool {
        guard let currentRaw, !currentRaw.isEmpty else { return false }
        return alias == currentRaw || info.modelId == currentRaw
    }

    static func currentInfo(
        currentRaw: String?,
        in models: [String: KimiConfigReader.ModelInfo]
    ) -> KimiConfigReader.ModelInfo? {
        models.first { isCurrent(alias: $0.key, info: $0.value, currentRaw: currentRaw) }?.value
    }

    /// Effort levels the current model accepts. Empty = the footer hides
    /// the effort segment (model declares no `support_efforts`).
    static func effortOptions(
        currentRaw: String?,
        in models: [String: KimiConfigReader.ModelInfo]
    ) -> [String] {
        currentInfo(currentRaw: currentRaw, in: models)?.supportEfforts ?? []
    }

    static func modelSwitchCommand(alias: String) -> String { "/model \(alias)" }
    static func effortSwitchCommand(level: String) -> String { "/effort \(level)" }
}

// MARK: - Popover content

struct KimiModelPopoverContent: View {
    let models: [String: KimiConfigReader.ModelInfo]
    let currentRaw: String?
    let onPick: (String) -> Void

    var body: some View {
        FrostedPopover {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(String(localized: "pane.modelPopover.title"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .tracking(0.8)
                        .textCase(.uppercase)
                        .foregroundColor(Palette.purpleClaude)
                    Text("/ Kimi")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Spacer()
                }
                Divider().opacity(0.06).padding(.vertical, 6)
                ForEach(KimiModelSwitcher.sortedAliases(models), id: \.self) { alias in
                    let info = models[alias] ?? KimiConfigReader.ModelInfo()
                    KimiModelRow(
                        alias: alias,
                        description: info.displayName ?? "",
                        isCurrent: KimiModelSwitcher.isCurrent(
                            alias: alias, info: info, currentRaw: currentRaw
                        ),
                        onTap: { onPick(alias) }
                    )
                }
            }
            .frame(width: 240, alignment: .leading)
        }
    }
}

private struct KimiModelRow: View {
    let alias: String
    let description: String
    let isCurrent: Bool
    let onTap: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            if isCurrent {
                Text("●")
                    .foregroundColor(Palette.purpleClaude)
                    .font(.system(size: 7))
            }
            Text(alias)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(isCurrent ? Palette.purpleClaude : .primary)
            Spacer()
            Text(description)
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 5)
        .background(hovering ? Color.white.opacity(0.06) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onTap)
    }
}

struct KimiEffortPopoverContent: View {
    let efforts: [String]
    let currentLevel: String?
    let defaultEffort: String?
    let currentModelLabel: String?
    let onPick: (String) -> Void

    var body: some View {
        FrostedPopover {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(String(localized: "pane.effortPopover.title"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .tracking(0.8)
                        .textCase(.uppercase)
                        .foregroundColor(Palette.purpleClaude)
                    Text(currentModelLabel.map { "/ \($0)" } ?? "")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Spacer()
                }
                Divider().opacity(0.06).padding(.vertical, 6)
                ForEach(efforts, id: \.self) { level in
                    KimiEffortRow(
                        name: level,
                        isDefault: level == defaultEffort,
                        isCurrent: level == currentLevel,
                        onTap: { onPick(level) }
                    )
                }
            }
            .frame(width: 240, alignment: .leading)
        }
    }
}

private struct KimiEffortRow: View {
    let name: String
    let isDefault: Bool
    let isCurrent: Bool
    let onTap: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            if isCurrent {
                Text("●")
                    .foregroundColor(Palette.purpleClaude)
                    .font(.system(size: 7))
            }
            Text(name)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(isCurrent ? Palette.purpleClaude : .primary)
            Spacer()
            if isDefault {
                Text(String(localized: "pane.kimiEffortPopover.default"))
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 5)
        .background(hovering ? Color.white.opacity(0.06) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onTap)
    }
}

// MARK: - Footer label buttons

struct KimiModelLabelButton: View {
    let label: String
    @Binding var isOpen: Bool
    let models: [String: KimiConfigReader.ModelInfo]
    let currentRaw: String?
    let onPick: (String) -> Void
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
            KimiModelPopoverContent(models: models, currentRaw: currentRaw, onPick: onPick)
        }
    }
}

struct KimiEffortLabelButton: View {
    let label: String
    @Binding var isOpen: Bool
    let efforts: [String]
    let defaultEffort: String?
    let currentModelLabel: String?
    let onPick: (String) -> Void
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
            KimiEffortPopoverContent(
                efforts: efforts,
                currentLevel: label,
                defaultEffort: defaultEffort,
                currentModelLabel: currentModelLabel,
                onPick: onPick
            )
        }
    }
}
