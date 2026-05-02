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

import Foundation

actor MemoryScanner {
    let homeDirectory: URL

    init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeDirectory = homeDirectory
    }

    /// Scan all globally-known memory locations:
    /// - ~/.claude/CLAUDE.md (global)
    /// - ~/.claude/projects/<encoded-cwd>/memory/*.md (auto-memory)
    /// Project-specific CLAUDE.md is scanned via scanProject(at:).
    func scan() async throws -> [MemoryNode] {
        var nodes: [MemoryNode] = []

        // Global CLAUDE.md
        let globalURL = homeDirectory.appendingPathComponent(".claude/CLAUDE.md")
        if FileManager.default.fileExists(atPath: globalURL.path),
           let text = try? String(contentsOf: globalURL) {
            let result = try MemoryParser.parse(text, filePath: globalURL.path, source: .global)
            nodes.append(contentsOf: result.nodes)
        }

        // Auto-memory directories
        let projectsRoot = homeDirectory.appendingPathComponent(".claude/projects")
        if FileManager.default.fileExists(atPath: projectsRoot.path),
           let projects = try? FileManager.default.contentsOfDirectory(at: projectsRoot, includingPropertiesForKeys: nil) {
            for project in projects {
                let memoryDir = project.appendingPathComponent("memory")
                guard FileManager.default.fileExists(atPath: memoryDir.path) else { continue }

                let cwdEncoded = project.lastPathComponent  // e.g. "-Users-foo-proj"
                let cwd = cwdEncoded.replacingOccurrences(of: "-", with: "/")

                if let mdFiles = try? FileManager.default.contentsOfDirectory(at: memoryDir, includingPropertiesForKeys: nil)
                    .filter({ $0.pathExtension == "md" }) {
                    for url in mdFiles {
                        guard let text = try? String(contentsOf: url) else { continue }
                        let result = try MemoryParser.parse(text, filePath: url.path, source: .autoMemory, projectCwd: cwd)
                        nodes.append(contentsOf: result.nodes)
                    }
                }
            }
        }

        return nodes
    }

    /// Scan a single project's CLAUDE.md (caller passes the project root dir).
    func scanProject(at dir: URL) async throws -> [MemoryNode] {
        let claudeMd = dir.appendingPathComponent("CLAUDE.md")
        guard let text = try? String(contentsOf: claudeMd) else { return [] }
        let result = try MemoryParser.parse(text, filePath: claudeMd.path, source: .userClaudeMd, projectCwd: dir.path)
        return result.nodes
    }
}
