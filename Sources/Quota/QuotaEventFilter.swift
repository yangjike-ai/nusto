// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

struct QuotaLoaderConfiguration: Sendable {
    let claudePrimaryURL: URL
    let claudeFallbackURL: URL
    let codexRootURL: URL

    static let defaults = QuotaLoaderConfiguration(
        claudePrimaryURL: ClaudeUsageReader.defaultCacheURL,
        claudeFallbackURL: ClaudeUsageReader.openIslandFallbackURL,
        codexRootURL: CodexUsageReader.defaultRootURL
    )
}

struct QuotaEventFilter: Sendable {
    let configuration: QuotaLoaderConfiguration

    func relevantURLs(from urls: [URL]) -> [URL] {
        var seen: Set<String> = []
        return urls.compactMap { url in
            let standardized = url.standardizedFileURL
            guard isRelevant(standardized), seen.insert(standardized.path).inserted else {
                return nil
            }
            return standardized
        }
    }

    func hasParentOnlyEvent(in urls: [URL]) -> Bool {
        urls.contains(where: isWatchedParent)
    }

    private func isRelevant(_ url: URL) -> Bool {
        let path = url.path
        if path == configuration.claudePrimaryURL.standardizedFileURL.path
            || path == configuration.claudeFallbackURL.standardizedFileURL.path {
            return true
        }

        let root = configuration.codexRootURL.standardizedFileURL.path
        return path.hasPrefix(root + "/")
            && url.lastPathComponent.hasPrefix("rollout-")
            && url.pathExtension == "jsonl"
    }

    private func isWatchedParent(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if path == configuration.claudePrimaryURL.deletingLastPathComponent().standardizedFileURL.path
            || path == configuration.claudeFallbackURL.deletingLastPathComponent().standardizedFileURL.path {
            return true
        }

        let root = configuration.codexRootURL.standardizedFileURL.path
        return path == root || path.hasPrefix(root + "/") && !isRelevant(url)
    }
}
