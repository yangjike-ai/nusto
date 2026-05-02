// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

struct QuotaSettingsPane: View {
    @EnvironmentObject var appModel: AppModel
    @State private var installer = ClaudeStatusLineInstaller()
    @State private var installState: InstallState = .checking

    enum InstallState {
        case checking, installed, notInstalled, claudeMissing
    }

    var body: some View {
        Form {
            Section {
                claudeRow
            } header: {
                Text("Claude Code Tracker")
                    .font(Typography.sectionLabel)
                    .foregroundColor(Palette.purpleClaude)
                    .tracking(LetterSpacing.sectionLabel)
            }

            Section {
                codexRow
            } header: {
                Text("Codex CLI Tracker")
                    .font(Typography.sectionLabel)
                    .foregroundColor(Palette.blueCodex)
                    .tracking(LetterSpacing.sectionLabel)
            }
        }
        .formStyle(.grouped)
        .onAppear { detectInstallState() }
    }

    private var claudeRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Statusline hook")
                Spacer()
                stateBadge
            }
            Text("Script path: \(installer.scriptURL.path)")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)

            Group {
                switch installState {
                case .installed:
                    Button("Uninstall") {
                        try? installer.uninstall()
                        detectInstallState()
                    }
                case .notInstalled:
                    Button("Install") {
                        try? installer.install()
                        detectInstallState()
                    }
                case .claudeMissing:
                    Text("Claude Code not detected. Install the CLI first.")
                        .foregroundColor(Palette.warning)
                case .checking:
                    ProgressView()
                }
            }
        }
    }

    private var codexRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Codex sessions")
                Spacer()
                if FileManager.default.fileExists(atPath: CodexUsageReader.defaultRootURL.path) {
                    Text("Detected")
                        .foregroundColor(Palette.success)
                        .font(Typography.body)
                } else {
                    Text("Not detected")
                        .foregroundColor(Palette.mutedText)
                        .font(Typography.body)
                }
            }
            Text("Codex needs no installation — nusto reads ~/.codex/sessions/rollout-*.jsonl directly.")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
        }
    }

    private var stateBadge: some View {
        switch installState {
        case .installed: return AnyView(Text("Installed").foregroundColor(Palette.success))
        case .notInstalled: return AnyView(Text("Not installed").foregroundColor(Palette.warning))
        case .claudeMissing: return AnyView(Text("Claude missing").foregroundColor(Palette.alertRed))
        case .checking: return AnyView(ProgressView().controlSize(.small))
        }
    }

    private func detectInstallState() {
        installState = .checking
        Task {
            let claudeExists = FileManager.default.fileExists(atPath: installer.claudeDir.path)
            let scriptExists = FileManager.default.fileExists(atPath: installer.scriptURL.path)
            await MainActor.run {
                if !claudeExists { installState = .claudeMissing }
                else if scriptExists { installState = .installed }
                else { installState = .notInstalled }
            }
        }
    }
}
