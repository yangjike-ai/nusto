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

import SwiftUI

/// Lets the user view / edit ghostty's active INI-style config. We
/// don't validate it (ghostty itself is the authority) — just save the
/// text and tell the user a restart is needed. Lives in the JSON
/// editor card for visual consistency even though the format is INI.
struct TerminalSettingsPane: View {
    @StateObject private var session: GhosttyConfigEditingSession

    init(configStore: GhosttyConfigStore = GhosttyConfigStore()) {
        _session = StateObject(wrappedValue: GhosttyConfigEditingSession(configStore: configStore))
    }

    var body: some View {
        SettingsPaneShell(title: String(localized: "settings.terminal.title")) {
            Text(String(localized: "settings.terminal.intro"))
                .font(Typography.body)
                .foregroundColor(SettingsGlass.secondaryText)

            JSONEditorCard(
                label: String(format: String(localized: "settings.terminal.editor.label"),
                              session.configStore.fileURL.path),
                placeholder: String(localized: "settings.editor.placeholder.restart"),
                text: $session.text,
                saveError: $session.saveError,
                onSave: { session.save() },
                onResetDefaults: { session.resetDefaults() },
                isSaveDisabled: !session.canSave
            )
        }
    }
}

final class GhosttyConfigEditingSession: ObservableObject {
    let configStore: GhosttyConfigStore
    @Published var text: String
    @Published var saveError: String?
    let canSave: Bool

    init(configStore: GhosttyConfigStore) {
        self.configStore = configStore
        do {
            text = try configStore.load()
            saveError = nil
            canSave = true
        } catch {
            text = ""
            saveError = error.localizedDescription
            canSave = false
        }
    }

    func save() {
        guard canSave else { return }

        do {
            try configStore.save(text)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }

    func resetDefaults() {
        text = GhosttyConfigStore.defaultsTemplate
    }
}

/// Reads / writes Ghostty's active config file. Plain text passthrough —
/// Ghostty handles parsing.
struct GhosttyConfigStore {
    let fileURL: URL

    init(fileURL: URL = Self.resolveFileURL()) {
        self.fileURL = fileURL
    }

    static let defaultsTemplate: String = {
        """
        # ghostty config — see https://ghostty.org/docs/config
        # Examples (uncomment to use):
        # font-family = "JetBrains Mono"
        # font-size = 13
        # theme = "Tokyo Night"
        # cursor-style = block
        # window-padding-x = 8
        # window-padding-y = 8
        """
    }()

    static func resolveFileURL(
        applicationSupportDirectory: URL = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        xdgConfigHome: String? = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"],
        fileManager: FileManager = .default
    ) -> URL {
        let applicationSupportRoot = applicationSupportDirectory
            .appendingPathComponent("com.mitchellh.ghostty")
        let xdgRoot: URL
        if let xdgConfigHome, !xdgConfigHome.isEmpty {
            xdgRoot = URL(fileURLWithPath: xdgConfigHome)
        } else {
            xdgRoot = homeDirectory.appendingPathComponent(".config")
        }
        let candidates = [
            applicationSupportRoot.appendingPathComponent("config.ghostty"),
            applicationSupportRoot.appendingPathComponent("config"),
            xdgRoot.appendingPathComponent("ghostty/config.ghostty"),
            xdgRoot.appendingPathComponent("ghostty/config")
        ]

        var firstExistingFile: URL?
        for candidate in candidates {
            guard let attributes = try? fileManager.attributesOfItem(atPath: candidate.path),
                  attributes[.type] as? FileAttributeType == .typeRegular else {
                continue
            }

            if firstExistingFile == nil {
                firstExistingFile = candidate
            }
            if (attributes[.size] as? NSNumber)?.intValue ?? 0 > 0 {
                return candidate
            }
        }

        return firstExistingFile ?? candidates[0]
    }

    func load(fileManager: FileManager = .default) throws -> String {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return Self.defaultsTemplate
        }
        return try String(contentsOf: fileURL, encoding: .utf8)
    }

    func save(_ text: String, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try text.write(to: fileURL, atomically: true, encoding: .utf8)
    }
}
