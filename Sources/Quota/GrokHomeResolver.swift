// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Darwin
import Foundation

enum GrokHomeSource: String, Equatable, Sendable {
    case settingsOverride
    case environment
    case defaultHome
}

/// A validated Grok home selected for one Nusto configuration generation.
///
/// The generation is intentionally process-local. Consumers that hold open
/// files or a billing subprocess use it to discard results from an older home
/// after Settings changes.
struct GrokHomeSelection: Equatable, Sendable {
    let url: URL
    let source: GrokHomeSource
    let generation: UUID
    let identity: GrokHomeFileIdentity?

    init(
        url: URL,
        source: GrokHomeSource,
        generation: UUID = UUID(),
        identity: GrokHomeFileIdentity? = nil
    ) {
        self.url = url
        self.source = source
        self.generation = generation
        self.identity = identity ?? GrokHomeFileIdentity.capture(at: url)
    }
}

struct GrokHomeFileIdentity: Equatable, Sendable {
    let device: UInt64
    let inode: UInt64

    static func capture(at url: URL) -> GrokHomeFileIdentity? {
        var status = stat()
        guard url.path.withCString({ Darwin.lstat($0, &status) }) == 0,
              status.st_mode & S_IFMT == S_IFDIR
        else { return nil }
        return GrokHomeFileIdentity(
            device: UInt64(status.st_dev),
            inode: UInt64(status.st_ino)
        )
    }
}

enum GrokHomeResolutionError: LocalizedError, Equatable {
    case empty(source: GrokHomeSource)
    case notAbsolute(String)
    case tooBroad(String)
    case symbolicLink(String)
    case missing(String)
    case notDirectory(String)
    case replaced(String)

    var errorDescription: String? {
        switch self {
        case .empty:
            "GROK_HOME is empty."
        case .notAbsolute:
            "GROK_HOME must be an absolute path."
        case .tooBroad:
            "GROK_HOME points to a directory that is too broad."
        case .symbolicLink:
            "GROK_HOME cannot contain symbolic links."
        case .missing:
            "GROK_HOME does not exist."
        case .notDirectory:
            "GROK_HOME is not a directory."
        case .replaced:
            "GROK_HOME changed after it was selected."
        }
    }
}

enum GrokHomeResolver {
    /// Resolve with the confirmed precedence:
    /// Settings override > inherited GROK_HOME > `~/.grok`.
    ///
    /// Resolution is validation-only. It never creates the selected directory.
    static func resolve(
        override: String?,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        generation: UUID = UUID()
    ) throws -> GrokHomeSelection {
        let source: GrokHomeSource
        let rawPath: String
        if let override {
            source = .settingsOverride
            rawPath = override
        } else if let inherited = environment["GROK_HOME"] {
            source = .environment
            rawPath = inherited
        } else {
            source = .defaultHome
            rawPath = homeDirectory.appendingPathComponent(".grok", isDirectory: true).path
        }

        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GrokHomeResolutionError.empty(source: source)
        }
        guard (trimmed as NSString).isAbsolutePath else {
            throw GrokHomeResolutionError.notAbsolute(trimmed)
        }

        let candidate = URL(
            fileURLWithPath: lexicallyStandardizedAbsolutePath(trimmed),
            isDirectory: true
        )
        let path = candidate.path
        let identity = try validateExistingDirectory(
            candidate,
            homeDirectory: homeDirectory,
            fileManager: fileManager
        )
        return GrokHomeSelection(
            url: candidate,
            source: source,
            generation: generation,
            identity: identity
        )
    }

    /// Re-check the selected directory immediately before a consumer opens,
    /// creates or removes anything below it.
    static func revalidate(
        _ selection: GrokHomeSelection,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws {
        let currentIdentity = try validateExistingDirectory(
            selection.url,
            homeDirectory: homeDirectory,
            fileManager: fileManager
        )
        guard let selectedIdentity = selection.identity,
              selectedIdentity == currentIdentity
        else {
            throw GrokHomeResolutionError.replaced(selection.url.path)
        }
    }

    /// Foundation canonicalizes `/private/var/...` back to the `/var`
    /// compatibility symlink when `standardizedFileURL` is used. That would
    /// make a caller-provided, symlink-free canonical path fail our own
    /// symlink check. Normalize `.` and `..` lexically without changing path
    /// aliases, then validate every real component below.
    private static func lexicallyStandardizedAbsolutePath(_ path: String) -> String {
        var normalizedComponents: [Substring] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".":
                continue
            case "..":
                if !normalizedComponents.isEmpty {
                    normalizedComponents.removeLast()
                }
            default:
                normalizedComponents.append(component)
            }
        }
        return "/" + normalizedComponents.joined(separator: "/")
    }

    private static func isBroad(_ path: String, homeDirectory: String) -> Bool {
        let pathComponents = URL(fileURLWithPath: path).pathComponents
        // Every direct child of `/` is a machine-wide scope (`/System`,
        // `/Library`, `/Applications`, `/dev`, `/Network`, and so on).
        if pathComponents.count <= 2 {
            return true
        }
        // `/private` is the canonical container for several machine-wide
        // roots. Reject exactly one child, while allowing narrow descendants
        // such as `/private/var/folders/.../project/.grok`.
        if pathComponents.count == 3, pathComponents[1] == "private" {
            return true
        }
        let fixedBroadPaths: Set<String> = [
            "/",
            "/Users",
            "/Volumes",
            "/private",
            "/private/tmp",
            "/tmp",
            "/var",
            "/opt",
            "/usr",
            "/etc",
        ]
        if fixedBroadPaths.contains(path) {
            return true
        }

        // Never let a typo turn Nusto's narrow Grok reads into a scan of the
        // user's whole home directory (or one of its ancestors).
        if path == homeDirectory {
            return true
        }
        let homeComponents = URL(fileURLWithPath: homeDirectory).pathComponents
        return pathComponents.count < homeComponents.count
            && homeComponents.starts(with: pathComponents)
    }

    private static func validateExistingDirectory(
        _ candidate: URL,
        homeDirectory: URL,
        fileManager: FileManager
    ) throws -> GrokHomeFileIdentity {
        let path = candidate.path
        let normalizedHome = lexicallyStandardizedAbsolutePath(homeDirectory.path)
        guard !isBroad(path, homeDirectory: normalizedHome) else {
            throw GrokHomeResolutionError.tooBroad(path)
        }

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw GrokHomeResolutionError.missing(path)
        }
        guard isDirectory.boolValue else {
            throw GrokHomeResolutionError.notDirectory(path)
        }
        guard !containsSymbolicLink(candidate, fileManager: fileManager) else {
            throw GrokHomeResolutionError.symbolicLink(path)
        }
        guard let identity = GrokHomeFileIdentity.capture(at: candidate) else {
            throw GrokHomeResolutionError.notDirectory(path)
        }
        return identity
    }

    private static func containsSymbolicLink(
        _ url: URL,
        fileManager: FileManager
    ) -> Bool {
        let components = url.pathComponents
        guard components.first == "/" else { return true }

        var current = URL(fileURLWithPath: "/", isDirectory: true)
        for component in components.dropFirst() {
            current.appendPathComponent(component)
            guard let attributes = try? fileManager.attributesOfItem(atPath: current.path) else {
                return true
            }
            if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
                return true
            }
        }
        return false
    }
}

enum GrokCLIDetector {
    static func isDetected(
        home: GrokHomeSelection?,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> Bool {
        var candidates: [URL] = []
        if let home,
           (try? GrokHomeResolver.revalidate(home, fileManager: fileManager)) != nil {
            candidates.append(home.url.appendingPathComponent("bin/grok"))
            let downloads = home.url.appendingPathComponent("downloads", isDirectory: true)
            if let artifacts = try? fileManager.contentsOfDirectory(
                at: downloads,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) {
                candidates += artifacts.filter {
                    AIKind.detect(executable: $0.lastPathComponent) == .grok
                }
            }
        }
        if let pathValue = environment["PATH"] {
            for directory in pathValue.split(separator: ":") where !directory.isEmpty {
                let base = URL(fileURLWithPath: String(directory), isDirectory: true)
                candidates += [
                    base.appendingPathComponent("grok"),
                    base.appendingPathComponent("xai-grok-pager"),
                ]
            }
        }
        return candidates.contains {
            fileManager.isExecutableFile(atPath: $0.path)
                && AIKind.detect(executable: $0.lastPathComponent) == .grok
        }
    }
}
