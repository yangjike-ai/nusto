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

    let runID: UUID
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
        bundleIdentifier: String?,
        allowedRoot: URL,
        currentUID: uid_t = getuid()
    ) throws -> Self? {
        guard let mode = environment["NUSTO_D5_EVIDENCE_MODE"] else { return nil }
        guard mode == "1", bundleIdentifier == requiredBundleIdentifier else {
            throw D5EvidenceConfigurationError.invalid
        }
        guard let runIDValue = nonEmpty(environment["NUSTO_D5_EVIDENCE_RUN_ID"]),
              let runID = canonicalUUID(runIDValue),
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
            .appendingPathComponent(runID.uuidString, isDirectory: true)
        guard rootPath == expectedRunRoot.path, canonicalAbsolutePath(rootPath) else {
            throw D5EvidenceConfigurationError.invalid
        }

        let allowedDirectory = try openAbsoluteDirectory(allowedPath, owner: currentUID)
        let runsDirectory = try openDirectory(at: allowedDirectory, named: "runs", owner: currentUID)
        let runDirectory = try openDirectory(at: runsDirectory, named: runID.uuidString, owner: currentUID)

        guard try readRegularFile(
            at: runDirectory,
            named: ".nusto-d5-evidence-root",
            owner: currentUID
        ) == runID.uuidString else {
            throw D5EvidenceConfigurationError.invalid
        }

        let updatesRoot = expectedRunRoot.appendingPathComponent("Updates", isDirectory: true)
        let workspaceRoot = expectedRunRoot.appendingPathComponent("Workspace", isDirectory: true)
        let settingsRoot = expectedRunRoot.appendingPathComponent("Settings", isDirectory: true)
        let managedDirectories = try ["Updates", "Workspace", "Settings"].map {
            try openDirectory(at: runDirectory, named: $0, owner: currentUID)
        }

        let outputEndpoint = try containedEndpoint(
            outputPath,
            below: expectedRunRoot,
            runDirectory: runDirectory,
            owner: currentUID
        )
        let startGateEndpoint = try optionalContainedEndpoint(
            environment["NUSTO_D5_EVIDENCE_START_GATE"],
            below: expectedRunRoot,
            runDirectory: runDirectory,
            owner: currentUID
        )
        let continueGateEndpoint = try optionalContainedEndpoint(
            environment["NUSTO_D5_EVIDENCE_CONTINUE_GATE"],
            below: expectedRunRoot,
            runDirectory: runDirectory,
            owner: currentUID
        )
        withExtendedLifetime(
            [allowedDirectory, runsDirectory, runDirectory]
                + managedDirectories
                + [outputEndpoint.parentDirectory]
                + [startGateEndpoint?.parentDirectory, continueGateEndpoint?.parentDirectory].compactMap { $0 }
        ) {}

        return Self(
            runID: runID,
            runRoot: expectedRunRoot,
            updatesRoot: updatesRoot,
            workspaceRoot: workspaceRoot,
            settingsRoot: settingsRoot,
            scenario: scenario,
            role: role,
            outputURL: outputEndpoint.url,
            startGateURL: startGateEndpoint?.url,
            continueGateURL: continueGateEndpoint?.url
        )
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func canonicalUUID(_ value: String) -> UUID? {
        guard let runID = UUID(uuidString: value), runID.uuidString == value else { return nil }
        return runID
    }

    private static func canonicalAbsolutePath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("//") && path.split(separator: "/").allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
    }

    private static func optionalContainedEndpoint(
        _ path: String?,
        below root: URL,
        runDirectory: D5FileDescriptor,
        owner: uid_t
    ) throws -> D5ValidatedEndpoint? {
        guard let path else { return nil }
        guard !path.isEmpty else { throw D5EvidenceConfigurationError.invalid }
        return try containedEndpoint(path, below: root, runDirectory: runDirectory, owner: owner)
    }

    private static func containedEndpoint(
        _ path: String,
        below root: URL,
        runDirectory: D5FileDescriptor,
        owner: uid_t
    ) throws -> D5ValidatedEndpoint {
        let rootPath = root.path
        guard canonicalAbsolutePath(path), path.hasPrefix(rootPath + "/") else {
            throw D5EvidenceConfigurationError.invalid
        }
        let components = String(path.dropFirst(rootPath.count + 1))
            .split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        guard !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
        else {
            throw D5EvidenceConfigurationError.invalid
        }

        var parent = runDirectory
        for component in components.dropLast() {
            parent = try openDirectory(at: parent, named: component, owner: owner)
        }
        try requireSafeRegularFileIfPresent(at: parent, named: components.last!, owner: owner)
        return D5ValidatedEndpoint(url: URL(fileURLWithPath: path), parentDirectory: parent)
    }

    private static func openAbsoluteDirectory(_ path: String, owner: uid_t) throws -> D5FileDescriptor {
        let root = try openDirectoryDescriptor(at: AT_FDCWD, named: "/")
        var directory = root
        for component in path.split(separator: "/") {
            directory = try openDirectory(at: directory, named: String(component), owner: nil)
        }
        try requireDirectory(directory, owner: owner)
        return directory
    }

    private static func openDirectory(
        at parent: D5FileDescriptor,
        named name: String,
        owner: uid_t?
    ) throws -> D5FileDescriptor {
        let directory = try openDirectoryDescriptor(at: parent.rawValue, named: name)
        try requireDirectory(directory, owner: owner)
        return directory
    }

    private static func openDirectoryDescriptor(at parent: Int32, named name: String) throws -> D5FileDescriptor {
        let descriptor = name.withCString {
            openat(parent, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw D5EvidenceConfigurationError.invalid }
        return D5FileDescriptor(descriptor)
    }

    private static func requireDirectory(_ descriptor: D5FileDescriptor, owner: uid_t?) throws {
        let metadata = try metadata(for: descriptor)
        guard metadata.isDirectory, owner == nil || metadata.owner == owner else {
            throw D5EvidenceConfigurationError.invalid
        }
    }

    private static func readRegularFile(
        at parent: D5FileDescriptor,
        named name: String,
        owner: uid_t
    ) throws -> String {
        let file = try openRegularFile(at: parent, named: name)
        let metadata = try metadata(for: file)
        guard metadata.isRegularFile, metadata.owner == owner else {
            throw D5EvidenceConfigurationError.invalid
        }
        let data = try FileHandle(fileDescriptor: file.rawValue, closeOnDealloc: false).readToEnd() ?? Data()
        guard let body = String(data: data, encoding: .utf8) else {
            throw D5EvidenceConfigurationError.invalid
        }
        return body
    }

    private static func requireSafeRegularFileIfPresent(
        at parent: D5FileDescriptor,
        named name: String,
        owner: uid_t
    ) throws {
        let descriptor = name.withCString {
            openat(parent.rawValue, $0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        }
        if descriptor < 0 {
            guard errno == ENOENT else { throw D5EvidenceConfigurationError.invalid }
            return
        }
        let file = D5FileDescriptor(descriptor)
        let metadata = try metadata(for: file)
        guard metadata.isRegularFile, metadata.owner == owner else {
            throw D5EvidenceConfigurationError.invalid
        }
    }

    private static func openRegularFile(at parent: D5FileDescriptor, named name: String) throws -> D5FileDescriptor {
        let descriptor = name.withCString {
            openat(parent.rawValue, $0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw D5EvidenceConfigurationError.invalid }
        return D5FileDescriptor(descriptor)
    }

    private static func metadata(for descriptor: D5FileDescriptor) throws -> D5FileMetadata {
        var value = stat()
        guard fstat(descriptor.rawValue, &value) == 0 else {
            throw D5EvidenceConfigurationError.invalid
        }
        return D5FileMetadata(mode: value.st_mode, owner: value.st_uid)
    }
}

private final class D5FileDescriptor {
    let rawValue: Int32

    init(_ rawValue: Int32) {
        self.rawValue = rawValue
    }

    deinit {
        close(rawValue)
    }
}

private struct D5ValidatedEndpoint {
    let url: URL
    let parentDirectory: D5FileDescriptor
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
