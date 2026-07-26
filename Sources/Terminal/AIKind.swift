// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

/// Classifies an AI agent CLI by the executable name. Per-pane label that
/// drives subtitle rows under each space in the sidebar — only AI terminals
/// surface; plain shells (zsh/bash/etc.) are nil and don't render a row.
public enum AIKind: String, Codable, CaseIterable, Sendable {
    case claudeCode
    case codex
    case kimi
    case grok
    case gemini
    case cursorAgent
    case aider
    case ghCopilot
    case continueDev

    /// Map an executable basename (or path) to a recognized AI flavor.
    /// Returns nil for plain shells or unknown commands. Matches case-insensitively.
    public static func detect(executable: String) -> AIKind? {
        let lower = (executable as NSString).lastPathComponent.lowercased()
        switch lower {
        case "claude", "claude-code", "cc":           return .claudeCode
        case "codex":                                 return .codex
        case "kimi", "kimi-code":                     return .kimi
        case "grok", "grok-macos-aarch64", "grok-macos-aarc",
             "xai-grok-pager":                         return .grok
        case "gemini", "gemini-cli":                  return .gemini
        case "cursor", "cursor-agent":                return .cursorAgent
        case "aider":                                 return .aider
        case "copilot", "gh-copilot":                 return .ghCopilot
        case "continue", "continue-cli":              return .continueDev
        default:
            return nil
        }
    }

    /// Short label suitable for fallback rendering when we can't draw the
    /// brand glyph (e.g. accessibility, debug). Two-letter so the chip stays
    /// uniform width.
    public var shortLabel: String {
        switch self {
        case .claudeCode:  return "CC"
        case .codex:       return "CX"
        case .kimi:        return "KM"
        case .grok:        return "G"
        case .gemini:      return "GM"
        case .cursorAgent: return "CR"
        case .aider:       return "AI"
        case .ghCopilot:   return "GH"
        case .continueDev: return "CT"
        }
    }

    /// Human-readable name for tooltips / debug.
    public var displayName: String {
        switch self {
        case .claudeCode:  return "Claude Code"
        case .codex:       return "Codex"
        case .kimi:        return "Kimi"
        case .grok:        return "Grok"
        case .gemini:      return "Gemini CLI"
        case .cursorAgent: return "Cursor Agent"
        case .aider:       return "Aider"
        case .ghCopilot:   return "GitHub Copilot CLI"
        case .continueDev: return "Continue.dev"
        }
    }
}
