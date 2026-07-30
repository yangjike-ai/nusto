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

struct SaveSelectionAsMemoryModal: View {
    let initialText: String
    let projects: [String]
    let onSave: (SaveRequest) -> Void
    let onCancel: () -> Void

    @State private var name: String = ""
    @State private var description: String = ""
    @State private var content: String
    @State private var selectedProject: String?

    init(initialText: String, projects: [String],
         onSave: @escaping (SaveRequest) -> Void,
         onCancel: @escaping () -> Void) {
        self.initialText = initialText
        self.projects = projects
        self.onSave = onSave
        self.onCancel = onCancel
        self._content = State(initialValue: initialText)
    }

    struct SaveRequest {
        var name: String
        var description: String
        var content: String
        var projectCwd: String?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "atlas.saveMemory.title"))
                .font(Typography.body.weight(.bold))
                .foregroundColor(.white)

            VStack(alignment: .leading) {
                Text(String(localized: "atlas.saveMemory.name")).font(Typography.tag).foregroundColor(Palette.subtleText)
                TextField(String(localized: "atlas.saveMemory.namePlaceholder"), text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading) {
                Text(String(localized: "atlas.saveMemory.description")).font(Typography.tag).foregroundColor(Palette.subtleText)
                TextField(String(localized: "atlas.saveMemory.descriptionPlaceholder"), text: $description)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading) {
                Text(String(localized: "atlas.saveMemory.content")).font(Typography.tag).foregroundColor(Palette.subtleText)
                TextEditor(text: $content)
                    .font(Typography.body)
                    .frame(height: 150)
                    .border(Color.white.opacity(0.1))
            }

            VStack(alignment: .leading) {
                Text(String(localized: "atlas.saveMemory.project")).font(Typography.tag).foregroundColor(Palette.subtleText)
                Picker("", selection: $selectedProject) {
                    Text(String(localized: "atlas.saveMemory.global")).tag(String?.none)
                    ForEach(projects, id: \.self) { project in
                        Text((project as NSString).lastPathComponent).tag(String?.some(project))
                    }
                }
                .pickerStyle(.menu)
            }

            HStack {
                Button(String(localized: "common.cancel"), role: .cancel) { onCancel() }
                Spacer()
                Button(String(localized: "common.save")) {
                    onSave(.init(name: name, description: description, content: content, projectCwd: selectedProject))
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .glassSurface(cornerRadius: 12)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Palette.cyan.opacity(0.30), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.5), radius: 32, x: 0, y: 8)
    }
}

@MainActor
enum SaveSelectionAsMemory {
    static func writeMemory(_ req: SaveSelectionAsMemoryModal.SaveRequest) throws -> URL {
        // Write to ~/.claude/projects/<encoded-cwd>/memory/<slug>.md
        let homeDir = FileManager.default.homeDirectoryForCurrentUser
        let claudeProjects = homeDir.appendingPathComponent(".claude/projects")
        let projectKey: String
        if let cwd = req.projectCwd {
            projectKey = "-" + cwd.replacingOccurrences(of: "/", with: "-")
        } else {
            projectKey = "-global"
        }
        let memDir = claudeProjects
            .appendingPathComponent(projectKey)
            .appendingPathComponent("memory")
        try FileManager.default.createDirectory(at: memDir, withIntermediateDirectories: true)

        let slug = req.name.lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "/", with: "_")
        let file = memDir.appendingPathComponent("\(slug).md")

        let body = """
        ---
        name: \(req.name)
        description: \(req.description)
        type: feedback
        ---

        \(req.content)
        """
        try body.write(to: file, atomically: true, encoding: .utf8)
        return file
    }
}
