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
    /// Resolved effective GROK_HOME. AppModel supplies the validated
    /// Settings/environment/default selection; standalone callers fall back
    /// to `<homeDirectory>/.grok`.
    var grokHomeDirectory: String? = nil
    /// Device/inode captured with the validated effective home. Required when
    /// `grokHomeDirectory` is explicit so a later symlink/directory swap
    /// cannot redirect Atlas reads.
    var grokHomeIdentity: GrokHomeFileIdentity? = nil

    func isEnabled(_ src: MemorySource) -> Bool {
        enabledSources[src] ?? src.defaultEnabled
    }

    static let defaultsLegacy = AtlasScanInput(
        enabledSources: Dictionary(uniqueKeysWithValues:
            MemorySource.allCases.map {
                // MemoryStore starts with this scope before AppModel has
                // loaded Settings and validated the effective GROK_HOME.
                // AppModel enables Grok memory with that validated home.
                ($0, $0 == .grokMemory ? false : $0.defaultEnabled)
            }
        ),
        customPaths: [],
        obsidianVaultPath: nil,
        customPathExtensions: ["md", "markdown"],
        workspaceCwds: [],
        grokHomeDirectory: nil,
        grokHomeIdentity: nil
    )
}

actor MemoryScanner: IncrementalMemoryScanning {
    let homeDirectory: URL
    private let fileDataLoader: @Sendable (URL) throws -> Data

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileDataLoader: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) }
    ) {
        self.homeDirectory = homeDirectory
        self.fileDataLoader = fileDataLoader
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
        let parser = DefaultMemoryFileParser()
        for file in try await scanFiles(scope: scope) {
            let parsed = try parser.parse(file)
            for node in parsed.nodes where seen.insert(node.id).inserted {
                nodes.append(node)
            }
        }
        return nodes
    }

    /// Discover and read source files without parsing them. The snapshot
    /// builder hashes these exact bytes and only parses changed records.
    func scanFiles(scope: AtlasScanInput) async throws -> [ScannedMemoryFile] {
        var files: [ScannedMemoryFile] = []

        if scope.isEnabled(.global) { files += scanGlobalClaudeMd() }
        if scope.isEnabled(.autoMemory) { files += scanClaudeAutoMemory() }
        if scope.isEnabled(.grokMemory) { files += scanGrokMemory(scope: scope) }
        if scope.isEnabled(.geminiMd) { files += scanGeminiUserDir() }

        for cwd in scope.workspaceCwds {
            let dir = URL(fileURLWithPath: cwd, isDirectory: true)
            if scope.isEnabled(.userClaudeMd) {
                files += scanFile(
                    at: dir.appendingPathComponent("CLAUDE.md"),
                    source: .userClaudeMd,
                    projectCwd: cwd
                )
            }
            if scope.isEnabled(.agentsMd) {
                files += scanFile(
                    at: dir.appendingPathComponent("AGENTS.md"),
                    source: .agentsMd,
                    projectCwd: cwd
                )
            }
            if scope.isEnabled(.geminiMd) {
                files += scanFile(
                    at: dir.appendingPathComponent("GEMINI.md"),
                    source: .geminiMd,
                    projectCwd: cwd
                )
            }
            if scope.isEnabled(.cursorRules) {
                files += scanCursorRules(in: dir, projectCwd: cwd)
            }
            if scope.isEnabled(.aiderHistory) {
                files += scanFile(
                    at: dir.appendingPathComponent(".aider.chat.history.md"),
                    source: .aiderHistory,
                    projectCwd: cwd
                )
            }
        }

        if scope.isEnabled(.obsidianVault), let vault = scope.obsidianVaultPath {
            files += scanDirectory(
                at: URL(fileURLWithPath: vault, isDirectory: true),
                source: .obsidianVault,
                extensions: ["md", "markdown"],
                projectCwd: nil
            )
        }

        if scope.isEnabled(.customPath) {
            for path in scope.customPaths {
                files += scanDirectory(
                    at: URL(fileURLWithPath: path, isDirectory: true),
                    source: .customPath,
                    extensions: scope.customPathExtensions,
                    projectCwd: nil
                )
            }
        }
        return deduplicatingCanonicalAgents(in: files)
    }

    /// Single project's CLAUDE.md (kept for callers that already use it).
    func scanProject(at dir: URL) async throws -> [MemoryNode] {
        let parser = DefaultMemoryFileParser()
        return try scanFile(
            at: dir.appendingPathComponent("CLAUDE.md"),
            source: .userClaudeMd,
            projectCwd: dir.path
        ).flatMap { try parser.parse($0).nodes }
    }

    // MARK: - Per-source scanners

    /// Global agent-instruction files: claude's `~/.claude/CLAUDE.md`
    /// plus kimi's `~/.kimi-code/AGENTS.md` (same role for kimi CLI).
    private func scanGlobalClaudeMd() -> [ScannedMemoryFile] {
        scanFile(
            at: homeDirectory.appendingPathComponent(".claude/CLAUDE.md"),
            source: .global,
            projectCwd: nil
        ) + scanFile(
            at: homeDirectory.appendingPathComponent(".kimi-code/AGENTS.md"),
            source: .global,
            projectCwd: nil
        )
    }

    private func scanClaudeAutoMemory() -> [ScannedMemoryFile] {
        var out: [ScannedMemoryFile] = []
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
                out += scanFile(at: url, source: .autoMemory, projectCwd: cwd)
            }
        }
        return out
    }

    /// Grok Build memory is intentionally narrow and read-only: the global
    /// MEMORY.md plus one immediate MEMORY.md per workspace directory. The
    /// adjacent `sessions/` trees are conversation timelines and must never
    /// enter Atlas.
    private func scanGrokMemory(scope: AtlasScanInput) -> [ScannedMemoryFile] {
        let grokHome = effectiveGrokHome(scope: scope)
        if scope.grokHomeDirectory != nil {
            guard let expectedIdentity = scope.grokHomeIdentity,
                  GrokHomeFileIdentity.capture(at: grokHome) == expectedIdentity
            else { return [] }
        }
        let root = grokHome.appendingPathComponent("memory")
        guard let rootValues = try? root.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
        ),
        rootValues.isDirectory == true,
        rootValues.isSymbolicLink != true else {
            return []
        }
        var out = scanGrokMemoryFile(
            at: root.appendingPathComponent("MEMORY.md"),
            projectCwd: nil
        )
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return out
        }
        for entry in entries {
            guard entry.lastPathComponent.caseInsensitiveCompare("sessions") != .orderedSame else {
                continue
            }
            guard let values = try? entry.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
            ),
            values.isDirectory == true,
            values.isSymbolicLink != true else {
                continue
            }
            out += scanGrokMemoryFile(
                at: entry.appendingPathComponent("MEMORY.md"),
                // Grok's directory name contains its own workspace slug/hash.
                // Keep that directory as the grouping identity rather than
                // misclassifying workspace memory as global; do not guess the
                // original project path.
                projectCwd: entry.path
            )
        }
        return out
    }

    private func scanGrokMemoryFile(
        at url: URL,
        projectCwd: String?
    ) -> [ScannedMemoryFile] {
        guard let values = try? url.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        ),
        values.isRegularFile == true,
        values.isSymbolicLink != true else {
            return []
        }
        return scanFile(at: url, source: .grokMemory, projectCwd: projectCwd)
    }

    private func scanGeminiUserDir() -> [ScannedMemoryFile] {
        let dir = homeDirectory.appendingPathComponent(".gemini")
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        return scanDirectory(
            at: dir,
            source: .geminiMd,
            extensions: ["md", "markdown"],
            projectCwd: nil
        )
    }

    private func scanCursorRules(in dir: URL, projectCwd: String) -> [ScannedMemoryFile] {
        var out: [ScannedMemoryFile] = []
        // Modern Cursor: <project>/.cursor/rules/*.md
        let rules = dir.appendingPathComponent(".cursor/rules")
        if FileManager.default.fileExists(atPath: rules.path) {
            out += scanDirectory(
                at: rules,
                source: .cursorRules,
                extensions: ["md", "mdc"],
                projectCwd: projectCwd
            )
        }
        // Legacy single-file: <project>/.cursorrules
        let legacy = dir.appendingPathComponent(".cursorrules")
        out += scanFile(at: legacy, source: .cursorRules, projectCwd: projectCwd)
        return out
    }

    private func effectiveGrokHome(scope: AtlasScanInput) -> URL {
        if let path = scope.grokHomeDirectory, !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return homeDirectory.appendingPathComponent(".grok", isDirectory: true)
    }

    /// Remembered workspace roots may contain both a symlink and its
    /// resolved path. Keep a single canonical AGENTS.md observation while
    /// leaving deliberately duplicated custom sources unchanged.
    private func deduplicatingCanonicalAgents(
        in files: [ScannedMemoryFile]
    ) -> [ScannedMemoryFile] {
        var seenAgents = Set<String>()
        return files.compactMap { file in
            guard file.source == .agentsMd else { return file }
            let canonical = URL(fileURLWithPath: file.filePath)
                .standardizedFileURL
                .resolvingSymlinksInPath()
                .standardizedFileURL
                .path
            guard seenAgents.insert(canonical).inserted else { return nil }
            return ScannedMemoryFile(
                filePath: canonical,
                sourceBytes: file.sourceBytes,
                text: file.text,
                source: file.source,
                projectCwd: URL(fileURLWithPath: canonical)
                    .deletingLastPathComponent()
                    .path
            )
        }
    }

    // MARK: - Generic helpers

    private func scanFile(
        at url: URL,
        source: MemorySource,
        projectCwd: String?
    ) -> [ScannedMemoryFile] {
        guard FileManager.default.fileExists(atPath: url.path),
              let bytes = try? fileDataLoader(url),
              let text = Self.decodeText(from: bytes) else { return [] }
        return [ScannedMemoryFile(
            filePath: url.path,
            sourceBytes: bytes,
            text: text,
            source: source,
            projectCwd: projectCwd
        )]
    }

    private static func decodeText(from bytes: Data) -> String? {
        let utf8BOM = Data([0xEF, 0xBB, 0xBF])
        if bytes.starts(with: utf8BOM) {
            return String(data: bytes.dropFirst(utf8BOM.count), encoding: .utf8)
        }
        let utf16LittleEndianBOM = Data([0xFF, 0xFE])
        if bytes.starts(with: utf16LittleEndianBOM) {
            return String(
                data: bytes.dropFirst(utf16LittleEndianBOM.count),
                encoding: .utf16LittleEndian
            )
        }
        let utf16BigEndianBOM = Data([0xFE, 0xFF])
        if bytes.starts(with: utf16BigEndianBOM) {
            return String(
                data: bytes.dropFirst(utf16BigEndianBOM.count),
                encoding: .utf16BigEndian
            )
        }
        return String(data: bytes, encoding: .utf8)
    }

    private func scanDirectory(
        at dir: URL,
        source: MemorySource,
        extensions: Set<String>,
        projectCwd: String?
    ) -> [ScannedMemoryFile] {
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        var out: [ScannedMemoryFile] = []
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
            out += scanFile(at: url, source: source, projectCwd: projectCwd)
        }
        return out
    }
}
