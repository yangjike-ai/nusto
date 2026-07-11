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

/// All inputs the scanner needs from outside the Atlas module: which
/// sources to scan, where the user's projects live, etc. AppModel
/// constructs one of these from SettingsModel.atlas + the workspace
/// list and hands it to `MemoryStore.refresh(scope:)`.
struct AtlasScanInput: Equatable, Sendable {
    var enabledSources: [MemorySource: Bool]
    var customPaths: [String]
    var obsidianVaultPath: String?
    var customPathExtensions: Set<String>
    /// Project root directories whose CLAUDE.md / AGENTS.md / GEMINI.md
    /// / .cursor/ / .aider* should be scanned.
    var workspaceCwds: [String]

    func isEnabled(_ src: MemorySource) -> Bool {
        enabledSources[src] ?? src.defaultEnabled
    }

    static let defaultsLegacy = AtlasScanInput(
        enabledSources: Dictionary(uniqueKeysWithValues:
            MemorySource.allCases.map { ($0, $0.defaultEnabled) }
        ),
        customPaths: [],
        obsidianVaultPath: nil,
        customPathExtensions: ["md", "markdown"],
        workspaceCwds: []
    )
}

actor MemoryScanner {
    let homeDirectory: URL

    init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeDirectory = homeDirectory
    }

    /// Backward-compatible entry — uses the legacy default scope
    /// (Claude global + auto-memory only).
    func scan() async throws -> [MemoryNode] {
        try await scan(scope: .defaultsLegacy)
    }

    /// Scan every enabled source. Each source contributes a disjoint
    /// chunk; collisions on (filePath, sectionPath) keep the first
    /// observation (stable IDs make this a no-op anyway).
    func scan(scope: AtlasScanInput) async throws -> [MemoryNode] {
        var nodes: [MemoryNode] = []
        var seen = Set<UUID>()

        func append(_ batch: [MemoryNode]) {
            for n in batch where !seen.contains(n.id) {
                seen.insert(n.id)
                nodes.append(n)
            }
        }

        if scope.isEnabled(.global) { append(try scanGlobalClaudeMd()) }
        if scope.isEnabled(.autoMemory) { append(try scanClaudeAutoMemory()) }
        if scope.isEnabled(.geminiMd) { append(try scanGeminiUserDir()) }

        for cwd in scope.workspaceCwds {
            let dir = URL(fileURLWithPath: cwd, isDirectory: true)
            if scope.isEnabled(.userClaudeMd) {
                append(try scanFile(at: dir.appendingPathComponent("CLAUDE.md"),
                                    source: .userClaudeMd, projectCwd: cwd))
            }
            if scope.isEnabled(.agentsMd) {
                append(try scanFile(at: dir.appendingPathComponent("AGENTS.md"),
                                    source: .agentsMd, projectCwd: cwd))
            }
            if scope.isEnabled(.geminiMd) {
                append(try scanFile(at: dir.appendingPathComponent("GEMINI.md"),
                                    source: .geminiMd, projectCwd: cwd))
            }
            if scope.isEnabled(.cursorRules) {
                append(try scanCursorRules(in: dir, projectCwd: cwd))
            }
            if scope.isEnabled(.aiderHistory) {
                append(try scanFile(at: dir.appendingPathComponent(".aider.chat.history.md"),
                                    source: .aiderHistory, projectCwd: cwd))
            }
        }

        if scope.isEnabled(.obsidianVault), let vault = scope.obsidianVaultPath {
            append(try scanDirectory(
                at: URL(fileURLWithPath: vault, isDirectory: true),
                source: .obsidianVault, extensions: ["md", "markdown"], projectCwd: nil
            ))
        }

        if scope.isEnabled(.customPath) {
            for path in scope.customPaths {
                append(try scanDirectory(
                    at: URL(fileURLWithPath: path, isDirectory: true),
                    source: .customPath,
                    extensions: scope.customPathExtensions,
                    projectCwd: nil
                ))
            }
        }

        return nodes
    }

    /// Single project's CLAUDE.md (kept for callers that already use it).
    func scanProject(at dir: URL) async throws -> [MemoryNode] {
        try scanFile(at: dir.appendingPathComponent("CLAUDE.md"),
                     source: .userClaudeMd, projectCwd: dir.path)
    }

    // MARK: - Per-source scanners

    private func scanGlobalClaudeMd() throws -> [MemoryNode] {
        try scanFile(at: homeDirectory.appendingPathComponent(".claude/CLAUDE.md"),
                     source: .global, projectCwd: nil)
    }

    private func scanClaudeAutoMemory() throws -> [MemoryNode] {
        var out: [MemoryNode] = []
        let projectsRoot = homeDirectory.appendingPathComponent(".claude/projects")
        guard FileManager.default.fileExists(atPath: projectsRoot.path),
              let projects = try? FileManager.default.contentsOfDirectory(
                at: projectsRoot, includingPropertiesForKeys: nil) else {
            return out
        }
        for project in projects {
            let memoryDir = project.appendingPathComponent("memory")
            guard FileManager.default.fileExists(atPath: memoryDir.path) else { continue }
            // Claude encodes the cwd as "-Users-foo-proj"; reverse it
            // for the project chip / breadcrumb.
            let cwd = project.lastPathComponent.replacingOccurrences(of: "-", with: "/")
            guard let mdFiles = try? FileManager.default.contentsOfDirectory(
                at: memoryDir, includingPropertiesForKeys: nil
            ).filter({ $0.pathExtension == "md" }) else { continue }
            for url in mdFiles {
                out.append(contentsOf:
                    (try? scanFile(at: url, source: .autoMemory, projectCwd: cwd)) ?? [])
            }
        }
        return out
    }

    private func scanGeminiUserDir() throws -> [MemoryNode] {
        let dir = homeDirectory.appendingPathComponent(".gemini")
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        return try scanDirectory(at: dir, source: .geminiMd,
                                 extensions: ["md", "markdown"], projectCwd: nil)
    }

    private func scanCursorRules(in dir: URL, projectCwd: String) throws -> [MemoryNode] {
        var out: [MemoryNode] = []
        // Modern Cursor: <project>/.cursor/rules/*.md
        let rules = dir.appendingPathComponent(".cursor/rules")
        if FileManager.default.fileExists(atPath: rules.path) {
            out += try scanDirectory(at: rules, source: .cursorRules,
                                     extensions: ["md", "mdc"], projectCwd: projectCwd)
        }
        // Legacy single-file: <project>/.cursorrules
        let legacy = dir.appendingPathComponent(".cursorrules")
        out += (try? scanFile(at: legacy, source: .cursorRules, projectCwd: projectCwd)) ?? []
        return out
    }

    // MARK: - Generic helpers

    private func scanFile(at url: URL, source: MemorySource, projectCwd: String?) throws -> [MemoryNode] {
        guard FileManager.default.fileExists(atPath: url.path),
              let text = try? String(contentsOf: url) else { return [] }
        let result = try MemoryParser.parse(text, filePath: url.path,
                                            source: source, projectCwd: projectCwd)
        return result.nodes
    }

    private func scanDirectory(
        at dir: URL,
        source: MemorySource,
        extensions: Set<String>,
        projectCwd: String?
    ) throws -> [MemoryNode] {
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        var out: [MemoryNode] = []
        // Walk recursively; cap at 500 files per directory tree to avoid
        // pathological vaults / accidentally pointing at "/".
        let enumerator = FileManager.default.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        var count = 0
        while let url = enumerator?.nextObject() as? URL {
            count += 1
            if count > 500 { break }
            guard extensions.contains(url.pathExtension.lowercased()) else { continue }
            out += (try? scanFile(at: url, source: source, projectCwd: projectCwd)) ?? []
        }
        return out
    }
}
