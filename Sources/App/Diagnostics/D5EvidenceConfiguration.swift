// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.

#if D5_EVIDENCE_HARNESS
import Darwin
import Foundation

struct D5EvidenceConfiguration: Sendable {
    enum Scenario: String, Codable, CaseIterable, Sendable {
        case dualInstance
        case interruptedDownload
        case interruptedStaging
        case legacySweep
        case successfulInstall
    }

    enum Role: String, Codable, Sendable {
        case owner
        case contender
        case terminator
        case recovery
        case sweep
        case install
    }

    static let requiredBundleIdentifier = "com.nusto.app.d5-evidence"

    let runID: String
    let runRoot: URL
    let updatesRoot: URL
    let workspaceRoot: URL
    let settingsRoot: URL
    let scenario: Scenario
    let role: Role
    let outputURL: URL
    let startGateURL: URL?
    let continueGateURL: URL?

    var managedRoots: [URL] {
        [updatesRoot, workspaceRoot, settingsRoot]
    }

    static func resolve(
        environment: [String: String],
        bundleIdentifier: String,
        allowedRoot: URL,
        currentUID: uid_t = getuid()
    ) throws -> Self? {
        guard let mode = environment["NUSTO_D5_EVIDENCE_MODE"] else { return nil }
        guard mode == "1", bundleIdentifier == requiredBundleIdentifier else {
            throw D5EvidenceConfigurationError.invalid
        }
        guard let runID = nonEmpty(environment["NUSTO_D5_EVIDENCE_RUN_ID"]),
              canonicalUUID(runID),
              let rootPath = nonEmpty(environment["NUSTO_D5_EVIDENCE_ROOT"]),
              let scenarioName = nonEmpty(environment["NUSTO_D5_EVIDENCE_SCENARIO"]),
              let scenario = Scenario(rawValue: scenarioName),
              let roleName = nonEmpty(environment["NUSTO_D5_EVIDENCE_ROLE"]),
              let role = Role(rawValue: roleName),
              let outputPath = nonEmpty(environment["NUSTO_D5_EVIDENCE_OUTPUT"])
        else {
            throw D5EvidenceConfigurationError.invalid
        }

        let allowedPath = allowedRoot.path
        guard canonicalAbsolutePath(allowedPath) else {
            throw D5EvidenceConfigurationError.invalid
        }
        let expectedRunRoot = allowedRoot
            .appendingPathComponent("runs", isDirectory: true)
            .appendingPathComponent(runID, isDirectory: true)
        guard rootPath == expectedRunRoot.path, canonicalAbsolutePath(rootPath) else {
            throw D5EvidenceConfigurationError.invalid
        }

        try requireDirectory(allowedRoot, owner: currentUID)
        try requireDirectory(allowedRoot.appendingPathComponent("runs", isDirectory: true), owner: currentUID)
        try requireDirectory(expectedRunRoot, owner: currentUID)

        let marker = expectedRunRoot.appendingPathComponent(".nusto-d5-evidence-root")
        guard try readMarker(marker, owner: currentUID) == runID else {
            throw D5EvidenceConfigurationError.invalid
        }

        let updatesRoot = expectedRunRoot.appendingPathComponent("Updates", isDirectory: true)
        let workspaceRoot = expectedRunRoot.appendingPathComponent("Workspace", isDirectory: true)
        let settingsRoot = expectedRunRoot.appendingPathComponent("Settings", isDirectory: true)
        for root in [updatesRoot, workspaceRoot, settingsRoot] {
            try requireDirectory(root, owner: currentUID)
        }

        let outputURL = try containedEndpoint(outputPath, below: expectedRunRoot, owner: currentUID)
        let startGateURL = try optionalContainedEndpoint(
            environment["NUSTO_D5_EVIDENCE_START_GATE"],
            below: expectedRunRoot,
            owner: currentUID
        )
        let continueGateURL = try optionalContainedEndpoint(
            environment["NUSTO_D5_EVIDENCE_CONTINUE_GATE"],
            below: expectedRunRoot,
            owner: currentUID
        )

        return Self(
            runID: runID,
            runRoot: expectedRunRoot,
            updatesRoot: updatesRoot,
            workspaceRoot: workspaceRoot,
            settingsRoot: settingsRoot,
            scenario: scenario,
            role: role,
            outputURL: outputURL,
            startGateURL: startGateURL,
            continueGateURL: continueGateURL
        )
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func canonicalUUID(_ value: String) -> Bool {
        UUID(uuidString: value)?.uuidString == value
    }

    private static func canonicalAbsolutePath(_ path: String) -> Bool {
        path.hasPrefix("/") && URL(fileURLWithPath: path).standardizedFileURL.path == path
    }

    private static func optionalContainedEndpoint(
        _ path: String?,
        below root: URL,
        owner: uid_t
    ) throws -> URL? {
        guard let path else { return nil }
        guard !path.isEmpty else { throw D5EvidenceConfigurationError.invalid }
        return try containedEndpoint(path, below: root, owner: owner)
    }

    private static func containedEndpoint(
        _ path: String,
        below root: URL,
        owner: uid_t
    ) throws -> URL {
        let rootPath = root.path
        guard canonicalAbsolutePath(path), path.hasPrefix(rootPath + "/") else {
            throw D5EvidenceConfigurationError.invalid
        }
        let relativePath = String(path.dropFirst(rootPath.count + 1))
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
        else {
            throw D5EvidenceConfigurationError.invalid
        }

        var parent = root
        for component in components.dropLast() {
            parent.appendPathComponent(String(component), isDirectory: true)
            try requireDirectory(parent, owner: owner)
        }
        let endpoint = parent.appendingPathComponent(String(components.last!))
        try requireSafeEndpointIfPresent(endpoint, owner: owner)
        return endpoint
    }

    private static func requireDirectory(_ url: URL, owner: uid_t) throws {
        let metadata = try noFollowMetadata(url)
        guard metadata.isDirectory, metadata.owner == owner else {
            throw D5EvidenceConfigurationError.invalid
        }
    }

    private static func requireSafeEndpointIfPresent(_ url: URL, owner: uid_t) throws {
        guard let metadata = try noFollowMetadataIfPresent(url) else { return }
        guard metadata.isRegularFile, metadata.owner == owner else {
            throw D5EvidenceConfigurationError.invalid
        }
    }

    private static func readMarker(_ url: URL, owner: uid_t) throws -> String {
        let beforeOpen = try noFollowMetadata(url)
        guard beforeOpen.isRegularFile, beforeOpen.owner == owner else {
            throw D5EvidenceConfigurationError.invalid
        }
        let descriptor = url.path.withCString { open($0, O_RDONLY | O_NOFOLLOW) }
        guard descriptor >= 0 else { throw D5EvidenceConfigurationError.invalid }
        defer { close(descriptor) }

        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              metadata.st_uid == owner
        else {
            throw D5EvidenceConfigurationError.invalid
        }
        let data = try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).readToEnd() ?? Data()
        guard let body = String(data: data, encoding: .utf8) else {
            throw D5EvidenceConfigurationError.invalid
        }
        return body
    }

    private static func noFollowMetadata(_ url: URL) throws -> D5FileMetadata {
        guard let metadata = try noFollowMetadataIfPresent(url) else {
            throw D5EvidenceConfigurationError.invalid
        }
        return metadata
    }

    private static func noFollowMetadataIfPresent(_ url: URL) throws -> D5FileMetadata? {
        var metadata = stat()
        let result = url.path.withCString { lstat($0, &metadata) }
        if result == 0 {
            return D5FileMetadata(mode: metadata.st_mode, owner: metadata.st_uid)
        }
        if errno == ENOENT { return nil }
        throw D5EvidenceConfigurationError.invalid
    }
}

private struct D5FileMetadata {
    let mode: mode_t
    let owner: uid_t

    var isDirectory: Bool { (mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) }
    var isRegularFile: Bool { (mode & mode_t(S_IFMT)) == mode_t(S_IFREG) }
}

private enum D5EvidenceConfigurationError: Error {
    case invalid
}
#endif
