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

import AppKit
import SwiftUI

/// "Browser" settings tab. Surfaces copy-only setup instructions for the
/// bundled `nusto-mcp` binary. It never executes a CLI or writes provider
/// configuration.
struct BrowserSettingsPane: View {
    private enum Provider: String, CaseIterable, Identifiable {
        case claudeCodex
        case grok

        var id: Self { self }

        var label: String {
            switch self {
            case .claudeCodex: "Claude / Codex"
            case .grok: "Grok"
            }
        }
    }

    @State private var provider: Provider = .claudeCodex
    @State private var copied: Bool = false

    var body: some View {
        SettingsPaneShell(title: String(localized: "settings.browser.title")) {
            mcpCard
            diagnosticsCard
        }
    }

    private var mcpCard: some View {
        SettingsRowCard(label: String(localized: "settings.browser.mcp.label")) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("", selection: $provider) {
                    ForEach(Provider.allCases) { provider in
                        Text(provider.label).tag(provider)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel(String(localized: "settings.browser.provider.label"))

                Text(provider == .grok
                     ? String(localized: "settings.browser.mcp.grok.body")
                     : String(localized: "settings.browser.mcp.body"))
                    .font(Typography.body)
                    .foregroundColor(SettingsGlass.secondaryText)

                ScrollView(.horizontal, showsIndicators: false) {
                    Text(command)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Palette.foreground)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .settingsInsetSurface(cornerRadius: 6)

                HStack(spacing: 6) {
                    Button(copied
                           ? String(localized: "settings.browser.mcp.copied")
                           : String(localized: "settings.browser.mcp.copy")) { copy() }
                        .buttonStyle(SettingsActionButtonStyle(kind: .secondary))
                    Spacer()
                }
            }
        }
    }

    private var diagnosticsCard: some View {
        SettingsRowCard(label: String(localized: "settings.browser.diagnostics.label")) {
            VStack(alignment: .leading, spacing: 8) {
                diagnosticRow(
                    label: "nusto-mcp",
                    value: Self.binaryIsExecutable
                        ? String(localized: "settings.browser.diagnostics.ready")
                        : String(localized: "settings.browser.diagnostics.missing"),
                    color: Self.binaryIsExecutable ? Palette.success : Palette.warning
                )
                Text(Self.binaryPath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(SettingsGlass.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text(String(localized: "settings.browser.diagnostics.copyOnly"))
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
            }
        }
    }

    private func diagnosticRow(label: String, value: String, color: Color) -> some View {
        HStack {
            Text(label)
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
            Spacer()
            Text(value)
                .font(Typography.tag)
                .foregroundColor(color)
        }
    }

    private var command: String {
        provider == .grok ? Self.grokCommand : Self.snippet
    }

    private func copy() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(command, forType: .string)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            copied = false
        }
    }

    /// Path to the bundled `nusto-mcp` binary inside the running app
    /// bundle. Works for both dev builds and `/Applications/nusto.app`.
    static var binaryPath: String {
        Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/nusto-mcp")
            .path
    }

    static var snippet: String {
        "{ \"mcpServers\": { \"nusto\": { \"command\": \"\(binaryPath)\" } } }"
    }

    static var grokCommand: String {
        grokCommand(binaryPath: binaryPath)
    }

    static func grokCommand(binaryPath: String) -> String {
        let escaped = binaryPath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
            .replacingOccurrences(of: "`", with: "\\`")
        return #"grok mcp add --scope user --transport stdio nusto -- "\#(escaped)""#
    }

    static var binaryIsExecutable: Bool {
        FileManager.default.isExecutableFile(atPath: binaryPath)
    }
}
