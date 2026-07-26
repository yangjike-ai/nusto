// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// 14×14 brand chip used by PaneSubItemRow's AI-pane branch.
struct AIIcon: View {
    let kind: AIKind

    var body: some View {
        ZStack {
            chipBackground
            glyph
                .frame(width: 9, height: 9)
                .foregroundColor(glyphColor)
        }
        .frame(width: 14, height: 14)
    }

    // MARK: - Chip background

    @ViewBuilder
    private var chipBackground: some View {
        if kind == .codex {
            // Only Codex gets a vertical purple→blue gradient (matches the
            // actual Codex CLI app icon). Per design doc T3 — 55% alpha so
            // it stays in the muted-brand register the other chips use.
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 139/255, green: 108/255, blue: 255/255).opacity(0.55),
                            Color(red:  83/255, green: 136/255, blue: 232/255).opacity(0.55)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(
                            Color(red: 160/255, green: 140/255, blue: 255/255).opacity(0.20),
                            lineWidth: 0.5
                        )
                )
        } else {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(chipBgColor)
                .overlay(chipBorder)
        }
    }

    @ViewBuilder
    private var chipBorder: some View {
        if kind == .cursorAgent || kind == .kimi || kind == .grok {
            // Near-black chips need a subtle outline so
            // they don't blend into the dark sidebar.
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
        } else {
            EmptyView()
        }
    }

    private var chipBgColor: Color {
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

    private var glyphColor: Color {
        switch kind {
        case .claudeCode:  return Color(red: 255/255, green: 178/255, blue: 154/255)
        case .codex:       return Color(red: 232/255, green: 224/255, blue: 255/255)
        case .kimi:        return .white
        case .grok:        return Color(red: 236/255, green: 245/255, blue: 255/255)
        case .gemini:      return Color(red: 125/255, green: 179/255, blue: 255/255)
        case .cursorAgent: return Color(red: 224/255, green: 224/255, blue: 224/255)
        case .aider:       return Color(red: 232/255, green: 154/255, blue: 138/255)
        case .ghCopilot:   return Color(red: 158/255, green: 227/255, blue: 125/255)
        case .continueDev: return Color(red: 180/255, green: 157/255, blue: 255/255)
        }
    }

    // MARK: - Glyph

    @ViewBuilder
    private var glyph: some View {
        switch kind {
        case .claudeCode:
            ClaudeAsteriskShape()
                .stroke(style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        case .codex:
            CodexPromptShape()
                .stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        case .kimi:
            KimiKShape()
                .stroke(style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
        case .grok:
            Text("G")
                .font(.system(size: 8, weight: .bold, design: .rounded))
                .baselineOffset(0.4)
        case .gemini:
            GeminiSparkleShape()
                .fill()
        case .cursorAgent:
            CursorArrowShape()
                .fill()
        case .aider:
            // No good 9px glyph — drop to a 2-letter monogram so the chip
            // still feels distinct.
            Text("ai")
                .font(.system(size: 7, weight: .heavy, design: .monospaced))
                .baselineOffset(0.5)
        case .ghCopilot:
            CopilotFaceShape()
                .stroke(style: StrokeStyle(lineWidth: 1.0, lineCap: .round, lineJoin: .round))
        case .continueDev:
            ContinueChevronShape()
                .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
    }

}
