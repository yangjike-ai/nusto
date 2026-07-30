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
    @EnvironmentObject private var appModel: AppModel
    @StateObject private var session: GhosttyConfigEditingSession

    init(configStore: GhosttyConfigStore = GhosttyConfigStore()) {
        _session = StateObject(wrappedValue: GhosttyConfigEditingSession(configStore: configStore))
    }

    var body: some View {
        SettingsPaneShell(title: String(localized: "settings.terminal.title")) {
            SettingsSection(label: String(localized: "settings.terminal.section.display")) {
                SettingsRowCard(
                    label: String(localized: "settings.terminal.footerBar.label"),
                    content: {
                        Text(String(localized: "settings.terminal.footerBar.hint"))
                            .font(Typography.tag)
                            .foregroundColor(SettingsGlass.secondaryText)
                    },
                    trailing: {
                        Toggle("", isOn: Binding(
                            get: { appModel.settings.general.showPaneFooterBar },
                            set: {
                                appModel.settings.general.showPaneFooterBar = $0
                                try? appModel.persist()
                            }
                        ))
                        .labelsHidden()
                    }
                )
            }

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
                isSaveDisabled: !session.canSave,
                onClear: { session.clear() },
                onReload: { session.reload() },
                isReloadDisabled: !session.canReload,
                isEditorDisabled: !session.canEdit
            )
        }
    }
}

struct TerminalConfigDraft {
    var text: String
    private var persistedText: String

    init(text: String) {
        self.text = text
        persistedText = text
    }

    var isDirty: Bool { text != persistedText }
    var canReload: Bool { !isDirty }

    mutating func clear() {
        text = ""
    }

    mutating func reset() {
        text = GhosttyConfigStore.defaultsTemplate
    }

    mutating func markSaved() {
        persistedText = text
    }

    mutating func replaceFromDisk(_ text: String) {
        self.text = text
        persistedText = text
    }
}

final class GhosttyConfigEditingSession: ObservableObject {
    let configStore: GhosttyConfigStore
    @Published var text: String {
        didSet { draft.text = text }
    }
    @Published var saveError: String?
    @Published private(set) var canEdit: Bool

    private var draft: TerminalConfigDraft
    private let load: () throws -> String
    private let saveText: (String) throws -> Void

    var canSave: Bool { canEdit }
    var isDirty: Bool { draft.isDirty }
    var canReload: Bool { !canEdit || draft.canReload }

    init(
        configStore: GhosttyConfigStore,
        load: (() throws -> String)? = nil,
        save: ((String) throws -> Void)? = nil
    ) {
        self.configStore = configStore
        self.load = load ?? { try configStore.load() }
        saveText = save ?? { try configStore.save($0) }
        do {
            let loadedText = try self.load()
            draft = TerminalConfigDraft(text: loadedText)
            text = loadedText
            saveError = nil
            canEdit = true
        } catch {
            draft = TerminalConfigDraft(text: "")
            text = ""
            saveError = error.localizedDescription
            canEdit = false
        }
    }

    func save() {
        guard canSave else { return }

        do {
            try saveText(text)
            draft.markSaved()
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }

    func clear() {
        guard canEdit else { return }
        draft.clear()
        text = draft.text
    }

    func resetDefaults() {
        guard canEdit else { return }
        draft.reset()
        text = draft.text
    }

    func reload() {
        guard canReload else { return }

        do {
            draft.replaceFromDisk(try load())
            text = draft.text
            canEdit = true
            saveError = nil
        } catch {
            saveError = error.localizedDescription
            canEdit = false
        }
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
