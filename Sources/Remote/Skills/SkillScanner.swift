import Foundation

/// Scans agent skill directories for the sessions currently published to the
/// remote server and parses the YAML frontmatter (`---` header) of each
/// SKILL.md for `name` / `description`. Directories scanned per session:
///
/// - kind `.claudeCode`: `<cwd>/.claude/skills/*/SKILL.md` (project first,
///   so it wins name collisions), then `~/.claude/skills/*/SKILL.md`
/// - kind `.kimi`: `~/.kimi-code/skills/*/SKILL.md`
/// - every kind: `~/.agents/skills/*/SKILL.md`
///
/// Two-level caching keeps the 1s publish loop cheap: a full rescan runs at
/// most once per `rescanInterval` (while the session inputs are unchanged),
/// and within a rescan each skills directory is only re-read when its
/// signature (SKILL.md paths + modification dates) changed.
final class SkillScanner {
    /// Wire cap per session, matching the remote protocol schema.
    static let maxSkillsPerSession = 50

    /// Field caps from the server's SkillDescriptorSchema. JS `max()` counts
    /// UTF-16 code units, so clamp by utf16 length: a verbose SKILL.md must
    /// never make the whole skill.list.replace event fail validation (the
    /// server answers invalid_payload and drops the connection).
    nonisolated static let maxSkillNameLength = 60
    nonisolated static let maxSkillDescriptionLength = 200
    nonisolated static let maxSkillSourceLength = 4096

    private static func clamped(_ value: String, maxLength: Int) -> String {
        guard value.utf16.count > maxLength else { return value }
        return String(decoding: value.utf16.prefix(maxLength), as: UTF16.self)
    }

    private let homeDirectory: URL
    private let rescanInterval: TimeInterval
    private let now: () -> Date
    private let fileDataLoader: (URL) throws -> Data

    private var lastScanAt: Date?
    private var lastInput: [SessionKey] = []
    private var lastResult: [RemoteSessionSkillList] = []
    private var directoryCache: [String: DirectoryCache] = [:]

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        rescanInterval: TimeInterval = 30,
        now: @escaping () -> Date = Date.init,
        fileDataLoader: @escaping (URL) throws -> Data = { try Data(contentsOf: $0) }
    ) {
        self.homeDirectory = homeDirectory
        self.rescanInterval = rescanInterval
        self.now = now
        self.fileDataLoader = fileDataLoader
    }

    /// Returns one entry per session that has at least one skill, in the
    /// order the sessions were given. Sessions without skills are omitted so
    /// the payload stays small; the phone treats "absent" as "no skills".
    func skillsBySession(for sessions: [RemoteSessionDescriptor]) -> [RemoteSessionSkillList] {
        let input = sessions.map { SessionKey(sessionId: $0.sessionId, kind: $0.kind, cwd: $0.cwd) }
        let timestamp = now()
        if let lastScanAt,
           input == lastInput,
           timestamp.timeIntervalSince(lastScanAt) < rescanInterval {
            return lastResult
        }
        lastScanAt = timestamp
        lastInput = input
        let result = sessions.compactMap { session -> RemoteSessionSkillList? in
            let skills = scanSkills(kind: session.kind, cwd: session.cwd)
            guard !skills.isEmpty else { return nil }
            return RemoteSessionSkillList(sessionId: session.sessionId, skills: skills)
        }
        lastResult = result
        return result
    }

    private func scanSkills(kind: RemoteSessionKind, cwd: String?) -> [RemoteSkillDescriptor] {
        var skills: [RemoteSkillDescriptor] = []
        var seenNames = Set<String>()
        for directory in skillDirectories(kind: kind, cwd: cwd) {
            for skill in scanSkillsDirectory(directory) {
                guard seenNames.insert(skill.name).inserted else { continue }
                skills.append(skill)
                if skills.count >= Self.maxSkillsPerSession { return skills }
            }
        }
        return skills
    }

    private func skillDirectories(kind: RemoteSessionKind, cwd: String?) -> [URL] {
        var directories: [URL] = []
        switch kind {
        case .claudeCode:
            // The registry abbreviates the descriptor cwd with `~`; expand it
            // back to a scannable absolute path.
            if let cwd {
                let expanded = (cwd as NSString).expandingTildeInPath
                directories.append(
                    URL(fileURLWithPath: expanded, isDirectory: true)
                        .appendingPathComponent(".claude/skills", isDirectory: true)
                )
            }
            directories.append(homeDirectory.appendingPathComponent(".claude/skills", isDirectory: true))
        case .kimi:
            directories.append(homeDirectory.appendingPathComponent(".kimi-code/skills", isDirectory: true))
        case .codex, .grok, .shell, .logs, .other:
            break
        }
        directories.append(homeDirectory.appendingPathComponent(".agents/skills", isDirectory: true))
        return directories
    }

    // MARK: - Directory scan with mtime cache

    private func scanSkillsDirectory(_ directory: URL) -> [RemoteSkillDescriptor] {
        let signature = directorySignature(directory)
        if let cached = directoryCache[directory.path], cached.signature == signature {
            return cached.skills
        }
        let skills = signature.keys.sorted().compactMap { path -> RemoteSkillDescriptor? in
            let url = URL(fileURLWithPath: path)
            guard let data = try? fileDataLoader(url),
                  let text = String(data: data, encoding: .utf8),
                  let frontmatter = Self.parseFrontmatter(text) else { return nil }
            return RemoteSkillDescriptor(
                name: Self.clamped(frontmatter.name, maxLength: Self.maxSkillNameLength),
                description: frontmatter.description.map {
                    Self.clamped($0, maxLength: Self.maxSkillDescriptionLength)
                },
                source: Self.clamped(path, maxLength: Self.maxSkillSourceLength)
            )
        }
        directoryCache[directory.path] = DirectoryCache(signature: signature, skills: skills)
        return skills
    }

    /// Map of `SKILL.md` path → modification date for every immediate
    /// subdirectory of `directory`. A missing directory, an added/removed
    /// skill, or an edited SKILL.md all change the signature.
    private func directorySignature(_ directory: URL) -> [String: Date] {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return [:]
        }
        var signature: [String: Date] = [:]
        for entry in entries {
            let file = directory
                .appendingPathComponent(entry, isDirectory: true)
                .appendingPathComponent("SKILL.md")
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
                  let mtime = attributes[.modificationDate] as? Date else { continue }
            signature[file.path] = mtime
        }
        return signature
    }

    // MARK: - Frontmatter parsing

    /// Minimal YAML-frontmatter reader: the file must open with a `---`
    /// line; keys are read until the closing `---`. Only single-line
    /// `name:` / `description:` values are supported (folded blocks are out
    /// of scope); surrounding quotes are stripped. Returns nil when the
    /// entry has no usable `name` — callers skip those skills.
    static func parseFrontmatter(_ text: String) -> (name: String, description: String?)? {
        var lines = text.components(separatedBy: .newlines)[...]
        guard let first = lines.first,
              first.trimmingCharacters(in: .whitespaces) == "---" else { return nil }
        lines = lines.dropFirst()
        var name: String?
        var description: String?
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" { break }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = unquote(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            switch key {
            case "name" where name == nil:
                name = value
            case "description" where description == nil:
                description = value
            default:
                break
            }
        }
        guard let name, !name.isEmpty else { return nil }
        if let description, description.isEmpty {
            return (name, nil)
        }
        return (name, description)
    }

    private static func unquote(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, let last = value.last,
              first == last, first == "\"" || first == "'" else { return value }
        return String(value.dropFirst().dropLast())
    }

    private struct SessionKey: Equatable {
        let sessionId: String
        let kind: RemoteSessionKind
        let cwd: String?
    }

    private struct DirectoryCache {
        let signature: [String: Date]
        let skills: [RemoteSkillDescriptor]
    }
}
