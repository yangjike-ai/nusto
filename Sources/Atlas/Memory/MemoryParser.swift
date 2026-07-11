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

enum MemoryParser {
    struct ParseResult: Equatable, Sendable {
        var nodes: [MemoryNode]
        var references: [String]    // raw target paths/strings extracted from links
    }

    static func parse(_ text: String, filePath: String, source: MemorySource, projectCwd: String? = nil) throws -> ParseResult {
        let frontmatter = extractFrontmatter(text)
        let bodyText = frontmatter?.body ?? text

        var nodes: [MemoryNode] = []
        let baseDisplayName = frontmatter?.name ?? deriveDisplayName(from: filePath)
        let rootNode = MemoryNode(
            filePath: filePath,
            displayName: baseDisplayName,
            content: bodyText,
            source: source,
            projectCwd: projectCwd
        )
        nodes.append(rootNode)

        // Walk H2/H3 only for user-written CLAUDE.md (not auto-memory; that's frontmatter-keyed)
        if source == .userClaudeMd || source == .global {
            nodes.append(contentsOf: extractSubsections(text: bodyText, parentNode: rootNode, filePath: filePath, source: source, projectCwd: projectCwd))
        }

        let refs = extractReferences(from: text, source: source)
        return ParseResult(nodes: nodes, references: refs)
    }

    /// Extract references from one node's effective content. Keeping this
    /// separate lets incremental Atlas builds reuse parsed nodes and
    /// references without changing the existing per-node edge semantics.
    static func references(in text: String, source: MemorySource) -> [String] {
        extractReferences(from: text, source: source)
    }

    // MARK: - Frontmatter

    private struct FrontmatterParse {
        var name: String?
        var description: String?
        var type: String?
        var body: String
    }

    private static func extractFrontmatter(_ text: String) -> FrontmatterParse? {
        guard text.hasPrefix("---\n") else { return nil }
        let after = text.dropFirst(4)
        guard let endRange = after.range(of: "\n---\n") else { return nil }
        let yaml = String(after[..<endRange.lowerBound])
        let body = String(after[endRange.upperBound...])

        var name: String?, desc: String?, type: String?
        for rawLine in yaml.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine)
            if line.hasPrefix("name:") { name = line.dropFirst("name:".count).trimmingCharacters(in: .whitespaces) }
            if line.hasPrefix("description:") { desc = line.dropFirst("description:".count).trimmingCharacters(in: .whitespaces) }
            if line.hasPrefix("type:") { type = line.dropFirst("type:".count).trimmingCharacters(in: .whitespaces) }
        }
        return FrontmatterParse(name: name, description: desc, type: type, body: body)
    }

    // MARK: - Subsections

    private static func extractSubsections(
        text: String, parentNode: MemoryNode,
        filePath: String, source: MemorySource, projectCwd: String?
    ) -> [MemoryNode] {
        var result: [MemoryNode] = []
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var currentH2: String?
        var currentH3: String?
        var currentBody: [String] = []

        func flush() {
            let displayName: String
            let sectionPath: [String]
            switch (currentH2, currentH3) {
            case (let h2?, nil):
                displayName = h2; sectionPath = [h2]
            case (let h2?, let h3?):
                displayName = h3; sectionPath = [h2, h3]
            default: return
            }
            let body = currentBody.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return }
            result.append(MemoryNode(
                filePath: filePath,
                sectionPath: sectionPath,
                displayName: displayName,
                content: body,
                source: source,
                projectCwd: projectCwd
            ))
        }

        for line in lines {
            if line.hasPrefix("## ") {
                flush()
                currentH2 = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                currentH3 = nil
                currentBody = []
            } else if line.hasPrefix("### ") {
                flush()
                currentH3 = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                currentBody = []
            } else {
                currentBody.append(line)
            }
        }
        flush()
        return result
    }

    // MARK: - References

    private static func extractReferences(from text: String, source: MemorySource) -> [String] {
        var refs: [String] = []
        // Match markdown links: [text](path)
        let mdLinkPattern = #"\[([^\]]+)\]\(([^\)]+)\)"#
        if let regex = try? NSRegularExpression(pattern: mdLinkPattern) {
            let nsText = text as NSString
            regex.enumerateMatches(in: text, range: NSRange(0..<nsText.length)) { match, _, _ in
                if let m = match, m.numberOfRanges >= 3 {
                    refs.append(nsText.substring(with: m.range(at: 2)))
                }
            }
        }
        // Match `see X.md` patterns
        let seePattern = #"\bsee\s+([\w\-_./]+\.md)"#
        if let regex = try? NSRegularExpression(pattern: seePattern, options: .caseInsensitive) {
            let nsText = text as NSString
            regex.enumerateMatches(in: text, range: NSRange(0..<nsText.length)) { match, _, _ in
                if let m = match, m.numberOfRanges >= 2 {
                    refs.append(nsText.substring(with: m.range(at: 1)))
                }
            }
        }
        if Self.includesBareClaudeMention(source: source), text.contains("CLAUDE.md") {
            refs.append("CLAUDE.md")
        }
        return refs
    }

    /// Bare-string mention "CLAUDE.md" only counts as a reference for
    /// claude-flavored sources. Without this gate, every obsidian /
    /// custom-path doc that mentions the string explodes into edges to
    /// every CLAUDE.md in the graph (the user-reported "near-complete
    /// graph at 314 nodes" symptom).
    private static func includesBareClaudeMention(source: MemorySource) -> Bool {
        switch source {
        case .global, .userClaudeMd, .autoMemory: return true
        default: return false
        }
    }

    private static func deriveDisplayName(from filePath: String) -> String {
        (filePath as NSString).lastPathComponent
    }
}
