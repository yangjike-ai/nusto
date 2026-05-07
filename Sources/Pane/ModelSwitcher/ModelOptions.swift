// Sources/Pane/ModelSwitcher/ModelOptions.swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

/// Static lists for the model/effort switcher popovers. Values are
/// pulled verbatim from https://code.claude.com/docs/en/model-config
/// (sections "Model aliases" and "Adjust effort level"). Update this
/// file when CC docs change; do not embed the lists elsewhere.
enum ModelOptions {

    struct ModelAlias: Equatable {
        let alias: String
        let description: String
    }

    struct EffortLevel: Equatable {
        let name: String
        let description: String?
    }

    static let primaryModels: [ModelAlias] = [
        .init(alias: "opus",    description: "Opus 4.7"),
        .init(alias: "sonnet",  description: "Sonnet 4.6"),
        .init(alias: "haiku",   description: "Haiku 4.5"),
        .init(alias: "default", description: "account default"),
    ]

    static let extendedModels: [ModelAlias] = [
        .init(alias: "opusplan",    description: "opus → sonnet"),
        .init(alias: "opus[1m]",    description: "opus · 1M ctx"),
        .init(alias: "sonnet[1m]",  description: "sonnet · 1M ctx"),
        .init(alias: "best",        description: "most capable"),
    ]

    static let effortLevels: [EffortLevel] = [
        .init(name: "low",    description: nil),
        .init(name: "medium", description: nil),
        .init(name: "high",   description: nil),
        .init(name: "xhigh",  description: "Opus 4.7 only"),
        .init(name: "max",    description: "session-only"),
        .init(name: "auto",   description: "model default"),
    ]

    enum EffortSupport: Equatable { case full, noXhigh, none }

    /// Classify by the prettified model label (e.g. "Opus 4.7"). Unknown
    /// or nil → `.full` so the popover doesn't gray things on speculation.
    /// `.none` triggers hiding the entire effort segment in the footer.
    static func effortSupport(for modelLabel: String?) -> EffortSupport {
        guard let raw = modelLabel?.lowercased(), !raw.isEmpty else { return .full }
        if raw.contains("opus 4.7") { return .full }
        if raw.contains("opus") || raw.contains("sonnet") { return .noXhigh }
        if raw.contains("haiku") { return .none }
        return .full
    }
}
