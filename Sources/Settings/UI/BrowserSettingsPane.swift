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

/// "Browser" settings tab. Surfaces the MCP-server JSON snippet that wires
/// the bundled `nusto-mcp` binary to Claude Code / Codex so an agent can
/// drive browser panes. Path is derived from `Bundle.main.bundleURL` so it
/// reflects the actual install location for both dev and shipped builds.
struct BrowserSettingsPane: View {
    @State private var copied: Bool = false

    var body: some View {
        SettingsPaneShell(title: String(localized: "settings.browser.title")) {
            mcpCard
        }
    }

    private var mcpCard: some View {
        SettingsRowCard(label: String(localized: "settings.browser.mcp.label")) {
            VStack(alignment: .leading, spacing: 10) {
                Text(String(localized: "settings.browser.mcp.body"))
                    .font(Typography.body)
                    .foregroundColor(Palette.subtleText)

                ScrollView(.horizontal, showsIndicators: false) {
                    Text(Self.snippet)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Palette.foreground)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.black.opacity(0.25))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
                        )
                )

                HStack(spacing: 6) {
                    Button(copied
                           ? String(localized: "settings.browser.mcp.copied")
                           : String(localized: "settings.browser.mcp.copy")) { copy() }
                        .buttonStyle(.bordered)
                    Spacer()
                }
            }
        }
    }

    private func copy() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(Self.snippet, forType: .string)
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
}
