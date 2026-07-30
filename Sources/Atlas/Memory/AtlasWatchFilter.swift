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

/// Narrows broad FSEvents notifications to files that can affect the
/// current Atlas scan scope. All comparisons use canonical paths because
/// FSEvents reports the resolved side of symlinked roots.
enum AtlasWatchFilter {
    struct Event: Sendable {
        let path: String
        let flags: FSEventStreamEventFlags

        fileprivate var isDirectory: Bool {
            flags & UInt32(kFSEventStreamEventFlagItemIsDir) != 0
        }

        fileprivate var isFile: Bool {
            flags & UInt32(kFSEventStreamEventFlagItemIsFile) != 0
        }
    }

    struct ResolvedScope {
        fileprivate let candidates: [Candidate]
        let watchDirectories: [String]

        func shouldRefresh(events: [Event]) -> Bool {
            guard !candidates.isEmpty else { return false }
            return events.lazy
                .map {
                    Event(
                        path: AtlasWatchFilter.canonical(URL(fileURLWithPath: $0.path)),
                        flags: $0.flags
                    )
                }
                .contains { event in candidates.contains { $0.matches(event) } }
        }
    }

    static func resolve(scope: AtlasScanInput, home: URL) -> ResolvedScope {
        ResolvedScope(
            candidates: candidates(scope: scope, home: home),
            watchDirectories: buildWatchDirectories(scope: scope, home: home)
        )
    }

    static func shouldRefresh(events: [Event], scope: AtlasScanInput, home: URL) -> Bool {
        resolve(scope: scope, home: home).shouldRefresh(events: events)
    }

    /// Directory roots suitable for `FSEventStreamCreate`. File-backed
    /// sources watch their containing directory; directory-backed sources
    /// watch only their configured root. Nested roots are collapsed.
    static func watchDirectories(scope: AtlasScanInput, home: URL) -> [String] {
        resolve(scope: scope, home: home).watchDirectories
    }

    private static func buildWatchDirectories(scope: AtlasScanInput, home: URL) -> [String] {
        var roots: [String] = []

        if scope.isEnabled(.global) {
            roots.append(canonical(home.appendingPathComponent(".claude", isDirectory: true)))
            roots.append(canonical(home.appendingPathComponent(".kimi-code", isDirectory: true)))
        }
        if scope.isEnabled(.autoMemory) {
            roots.append(canonical(home.appendingPathComponent(".claude/projects", isDirectory: true)))
        }
        if scope.isEnabled(.grokMemory) {
            let grokHome = effectiveGrokHome(scope: scope, home: home)
            let memoryRoot = grokHome.appendingPathComponent("memory", isDirectory: true)
            if hasExpectedGrokHomeIdentity(scope: scope, grokHome: grokHome),
               FileManager.default.fileExists(atPath: grokHome.path),
               isSafeGrokMemoryRoot(memoryRoot) {
                roots.append(canonical(
                    memoryRoot
                ))
            }
        }
        if scope.isEnabled(.geminiMd) {
            roots.append(canonical(home.appendingPathComponent(".gemini", isDirectory: true)))
        }
        if !scope.workspaceCwds.isEmpty, workspaceSourcesEnabled(scope) {
            roots += scope.workspaceCwds.map {
                canonical(URL(fileURLWithPath: $0, isDirectory: true))
            }
        }
        if scope.isEnabled(.obsidianVault), let path = scope.obsidianVaultPath {
            roots.append(canonical(URL(fileURLWithPath: path, isDirectory: true)))
        }
        if scope.isEnabled(.customPath) {
            roots += scope.customPaths.map {
                canonical(URL(fileURLWithPath: $0, isDirectory: true))
            }
        }

        let existingRoots = roots.map(nearestExistingDirectory)
        let ordered = Array(Set(existingRoots)).sorted {
            let lhsDepth = $0.split(separator: "/").count
            let rhsDepth = $1.split(separator: "/").count
            return lhsDepth == rhsDepth ? $0 < $1 : lhsDepth < rhsDepth
        }
        var collapsed: [String] = []
        for root in ordered where !collapsed.contains(where: { isSameOrAncestor($0, of: root) }) {
            collapsed.append(root)
        }
        return collapsed.sorted()
    }

    /// FSEvents cannot attach to a path that does not exist. Keep the
    /// configured candidates narrow, but install the stream at the closest
    /// existing ancestor so creation of the configured root is observable.
    private static func nearestExistingDirectory(_ path: String) -> String {
        var candidate = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        var isDirectory: ObjCBool = false
        while !FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory)
                || !isDirectory.boolValue {
            let parent = candidate.deletingLastPathComponent()
            guard parent.path != candidate.path else { return "/" }
            candidate = parent
            isDirectory = false
        }
        return canonical(candidate)
    }

    fileprivate enum CandidateKind {
        case exactFile
        case directory(extensions: Set<String>)
        case claudeAutoMemory
        case grokMemory
    }

    fileprivate struct Candidate {
        let path: String
        let kind: CandidateKind

        func matches(_ event: Event) -> Bool {
            let changed = event.path
            if changed == path || isSameOrAncestor(changed, of: path) {
                return true
            }
            guard isSameOrAncestor(path, of: changed) else { return false }

            switch kind {
            case .exactFile:
                return false
            case .directory(let extensions):
                if event.isDirectory { return true }
                guard event.isFile else { return true }
                let ext = URL(fileURLWithPath: changed).pathExtension.lowercased()
                return extensions.contains(ext)
            case .claudeAutoMemory:
                let relative = String(changed.dropFirst(path.count + 1))
                let components = relative.split(separator: "/")
                let ext = URL(fileURLWithPath: changed).pathExtension.lowercased()
                if components.contains("memory") {
                    if event.isDirectory { return true }
                    guard event.isFile else { return true }
                    return ext == "md"
                }
                // A directory-only event may represent creation/removal of
                // a nested memory directory. Concrete transcript files are
                // rejected, including the high-frequency JSONL append path.
                if event.isDirectory { return true }
                return !event.isFile
            case .grokMemory:
                let relative = String(changed.dropFirst(path.count + 1))
                let components = relative.split(separator: "/")
                if event.isDirectory {
                    // The memory root or one immediate workspace directory
                    // can add/remove a MEMORY.md. Never follow sessions/.
                    return components.count <= 1
                        && components.first?.lowercased() != "sessions"
                }
                guard event.isFile || (!event.isFile && !event.isDirectory) else {
                    return false
                }
                return components == ["MEMORY.md"]
                    || (
                        components.count == 2
                            && components.first?.lowercased() != "sessions"
                            && components.last == "MEMORY.md"
                    )
            }
        }
    }

    private static func candidates(scope: AtlasScanInput, home: URL) -> [Candidate] {
        var result: [Candidate] = []

        if scope.isEnabled(.global) {
            result.append(Candidate(
                path: canonical(home.appendingPathComponent(".claude/CLAUDE.md")),
                kind: .exactFile
            ))
            result.append(Candidate(
                path: canonical(home.appendingPathComponent(".kimi-code/AGENTS.md")),
                kind: .exactFile
            ))
        }
        if scope.isEnabled(.autoMemory) {
            result.append(Candidate(
                path: canonical(home.appendingPathComponent(".claude/projects", isDirectory: true)),
                kind: .claudeAutoMemory
            ))
        }
        if scope.isEnabled(.grokMemory) {
            let grokHome = effectiveGrokHome(scope: scope, home: home)
            let memoryRoot = grokHome.appendingPathComponent("memory", isDirectory: true)
            if hasExpectedGrokHomeIdentity(scope: scope, grokHome: grokHome),
               isSafeGrokMemoryRoot(memoryRoot) {
                result.append(Candidate(
                    path: canonical(memoryRoot),
                    kind: .grokMemory
                ))
            }
        }
        if scope.isEnabled(.geminiMd) {
            result.append(Candidate(
                path: canonical(home.appendingPathComponent(".gemini", isDirectory: true)),
                kind: .directory(extensions: ["md", "markdown"])
            ))
        }

        for cwd in scope.workspaceCwds {
            let workspace = URL(fileURLWithPath: cwd, isDirectory: true)
            if scope.isEnabled(.userClaudeMd) {
                result.append(Candidate(
                    path: canonical(workspace.appendingPathComponent("CLAUDE.md")),
                    kind: .exactFile
                ))
            }
            if scope.isEnabled(.agentsMd) {
                result.append(Candidate(
                    path: canonical(workspace.appendingPathComponent("AGENTS.md")),
                    kind: .exactFile
                ))
            }
            if scope.isEnabled(.geminiMd) {
                result.append(Candidate(
                    path: canonical(workspace.appendingPathComponent("GEMINI.md")),
                    kind: .exactFile
                ))
            }
            if scope.isEnabled(.cursorRules) {
                result.append(Candidate(
                    path: canonical(workspace.appendingPathComponent(".cursor/rules", isDirectory: true)),
                    kind: .directory(extensions: ["md", "mdc"])
                ))
                result.append(Candidate(
                    path: canonical(workspace.appendingPathComponent(".cursorrules")),
                    kind: .exactFile
                ))
            }
            if scope.isEnabled(.aiderHistory) {
                result.append(Candidate(
                    path: canonical(workspace.appendingPathComponent(".aider.chat.history.md")),
                    kind: .exactFile
                ))
            }
        }

        if scope.isEnabled(.obsidianVault), let path = scope.obsidianVaultPath {
            result.append(Candidate(
                path: canonical(URL(fileURLWithPath: path, isDirectory: true)),
                kind: .directory(extensions: ["md", "markdown"])
            ))
        }
        if scope.isEnabled(.customPath) {
            let extensions = Set(scope.customPathExtensions.map { $0.lowercased() })
            result += scope.customPaths.map {
                Candidate(
                    path: canonical(URL(fileURLWithPath: $0, isDirectory: true)),
                    kind: .directory(extensions: extensions)
                )
            }
        }

        return result
    }

    private static func workspaceSourcesEnabled(_ scope: AtlasScanInput) -> Bool {
        scope.isEnabled(.userClaudeMd)
            || scope.isEnabled(.agentsMd)
            || scope.isEnabled(.geminiMd)
            || scope.isEnabled(.cursorRules)
            || scope.isEnabled(.aiderHistory)
    }

    private static func effectiveGrokHome(scope: AtlasScanInput, home: URL) -> URL {
        if let path = scope.grokHomeDirectory, !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return home.appendingPathComponent(".grok", isDirectory: true)
    }

    private static func hasExpectedGrokHomeIdentity(
        scope: AtlasScanInput,
        grokHome: URL
    ) -> Bool {
        guard scope.grokHomeDirectory != nil else { return true }
        guard let expectedIdentity = scope.grokHomeIdentity else { return false }
        return GrokHomeFileIdentity.capture(at: grokHome) == expectedIdentity
    }

    /// A missing memory directory is safe to watch through the validated
    /// Grok home so its later creation is observed. An existing symlink is
    /// rejected to keep Atlas from attaching to an unrelated tree.
    private static func isSafeGrokMemoryRoot(_ root: URL) -> Bool {
        if let attributes = try? FileManager.default.attributesOfItem(atPath: root.path),
           attributes[.type] as? FileAttributeType == .typeSymbolicLink {
            return false
        }
        guard FileManager.default.fileExists(atPath: root.path) else { return true }
        guard let values = try? root.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
        ) else {
            return false
        }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private static func canonical(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func isSameOrAncestor(_ ancestor: String, of path: String) -> Bool {
        path == ancestor || path.hasPrefix(ancestor + "/")
    }
}
