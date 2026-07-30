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
    private let authority: D5RootAuthority

    var managedRoots: [URL] {
        [updatesRoot, workspaceRoot, settingsRoot]
    }

    static func resolve(
        environment: [String: String],
        bundleIdentifier: String?,
        allowedRoot: URL,
        currentUID: uid_t = getuid()
    ) throws -> Self? {
        let keys = ["NUSTO_D5_EVIDENCE_MODE", "NUSTO_D5_EVIDENCE_RUN_ID", "NUSTO_D5_EVIDENCE_ROOT", "NUSTO_D5_EVIDENCE_SCENARIO", "NUSTO_D5_EVIDENCE_ROLE", "NUSTO_D5_EVIDENCE_OUTPUT", "NUSTO_D5_EVIDENCE_START_GATE", "NUSTO_D5_EVIDENCE_CONTINUE_GATE"]
        let hasEvidenceKey = keys.contains { environment[$0] != nil }
        guard bundleIdentifier == requiredBundleIdentifier || hasEvidenceKey else { return nil }
        guard let mode = environment["NUSTO_D5_EVIDENCE_MODE"] else { throw D5EvidenceConfigurationError.invalid }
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

        let marker = try readRegularFile(
            at: runDirectory,
            named: ".nusto-d5-evidence-root",
            owner: currentUID
        )
        guard marker.body == runID.uuidString else {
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
            namespace: "Output",
            owner: currentUID
        )
        let startGateEndpoint = try optionalContainedEndpoint(
            environment["NUSTO_D5_EVIDENCE_START_GATE"],
            below: expectedRunRoot,
            runDirectory: runDirectory,
            namespace: "Gates",
            owner: currentUID
        )
        let continueGateEndpoint = try optionalContainedEndpoint(
            environment["NUSTO_D5_EVIDENCE_CONTINUE_GATE"],
            below: expectedRunRoot,
            runDirectory: runDirectory,
            namespace: "Gates",
            owner: currentUID
        )
        let endpoints = [outputEndpoint] + [startGateEndpoint, continueGateEndpoint].compactMap { $0 }
        guard Set(endpoints.map(\.url.path)).count == endpoints.count,
              !endpoints.contains(where: { $0.identity == marker.identity }),
              Set(endpoints.compactMap(\.identity)).count == endpoints.compactMap(\.identity).count
        else { throw D5EvidenceConfigurationError.invalid }
        let authority = try D5RootAuthority(
            allowedPath: allowedPath,
            runID: runID.uuidString,
            owner: currentUID,
            directories: [allowedDirectory, runsDirectory, runDirectory] + managedDirectories,
            identities: try ([allowedDirectory, runsDirectory, runDirectory] + managedDirectories).map(identity),
            marker: marker,
            output: D5EndpointAuthority(
                parent: outputEndpoint.parentDirectory,
                parentIdentity: try identity(for: outputEndpoint.parentDirectory),
                canonicalParentPath: outputEndpoint.url.deletingLastPathComponent().path,
                leafName: outputEndpoint.url.lastPathComponent
            ),
            startGate: try startGateEndpoint.map { endpoint in
                D5EndpointAuthority(
                    parent: endpoint.parentDirectory,
                    parentIdentity: try identity(for: endpoint.parentDirectory),
                    canonicalParentPath: endpoint.url.deletingLastPathComponent().path,
                    leafName: endpoint.url.lastPathComponent
                )
            },
            continueGate: try continueGateEndpoint.map { endpoint in
                D5EndpointAuthority(
                    parent: endpoint.parentDirectory,
                    parentIdentity: try identity(for: endpoint.parentDirectory),
                    canonicalParentPath: endpoint.url.deletingLastPathComponent().path,
                    leafName: endpoint.url.lastPathComponent
                )
            }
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
            continueGateURL: continueGateEndpoint?.url,
            authority: authority
        )
    }

    /// Call immediately before constructing any pathname-based bootstrap or destructive evidence operation.
    func requireCurrentAuthority() throws { try authority.requireCurrentAuthority() }

    func withRunRootFileDescriptor<T>(_ body: (Int32) throws -> T) throws -> T {
        try requireCurrentAuthority()
        return try authority.withRunRootFileDescriptor(body)
    }

    func withOutputParentFileDescriptor<T>(_ body: (Int32, String) throws -> T) throws -> T {
        try requireCurrentAuthority()
        let value = try authority.withOutputParentFileDescriptor(body)
        try requireCurrentAuthority()
        return value
    }

    func withStartGateParentFileDescriptor<T>(_ body: (Int32, String) throws -> T) throws -> T {
        try requireCurrentAuthority()
        let value = try authority.withStartGateParentFileDescriptor(body)
        try requireCurrentAuthority()
        return value
    }

    func withContinueGateParentFileDescriptor<T>(_ body: (Int32, String) throws -> T) throws -> T {
        try requireCurrentAuthority()
        let value = try authority.withContinueGateParentFileDescriptor(body)
        try requireCurrentAuthority()
        return value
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
        namespace: String,
        owner: uid_t
    ) throws -> D5ValidatedEndpoint? {
        guard let path else { return nil }
        guard !path.isEmpty else { throw D5EvidenceConfigurationError.invalid }
        return try containedEndpoint(path, below: root, runDirectory: runDirectory, namespace: namespace, owner: owner)
    }

    private static func containedEndpoint(
        _ path: String,
        below root: URL,
        runDirectory: D5FileDescriptor,
        namespace: String,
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
        guard components.first == namespace, components.count >= 2,
              components.dropFirst().allSatisfy(canonicalEndpointName)
        else { throw D5EvidenceConfigurationError.invalid }
        let identity = try requireSafeRegularFileIfPresent(at: parent, named: components.last!, owner: owner)
        return D5ValidatedEndpoint(url: URL(fileURLWithPath: path), parentDirectory: parent, identity: identity)
    }

    private static func canonicalEndpointName(_ name: String) -> Bool {
        guard let first = name.utf8.first, (first >= 48 && first <= 57) || (first >= 97 && first <= 122) else { return false }
        return name.utf8.dropFirst().allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 122) || $0 == 46 || $0 == 95 || $0 == 45 }
    }

    fileprivate static func openAbsoluteDirectory(_ path: String, owner: uid_t) throws -> D5FileDescriptor {
        let root = try openDirectoryDescriptor(at: AT_FDCWD, named: "/")
        var directory = root
        for component in path.split(separator: "/") {
            directory = try openDirectory(at: directory, named: String(component), owner: nil)
        }
        try requireDirectory(directory, owner: owner)
        return directory
    }

    fileprivate static func openDirectory(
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

    fileprivate static func readRegularFile(
        at parent: D5FileDescriptor,
        named name: String,
        owner: uid_t
    ) throws -> D5ValidatedRegularFile {
        let file = try openRegularFile(at: parent, named: name)
        let metadata = try metadata(for: file)
        guard metadata.isRegularFile, metadata.owner == owner else {
            throw D5EvidenceConfigurationError.invalid
        }
        return D5ValidatedRegularFile(body: try readBody(from: file), identity: try identity(for: file), descriptor: file)
    }

    private static func requireSafeRegularFileIfPresent(
        at parent: D5FileDescriptor,
        named name: String,
        owner: uid_t
    ) throws -> D5FileIdentity? {
        let descriptor = name.withCString {
            openat(parent.rawValue, $0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        }
        if descriptor < 0 {
            guard errno == ENOENT else { throw D5EvidenceConfigurationError.invalid }
            return nil
        }
        let file = D5FileDescriptor(descriptor)
        let metadata = try metadata(for: file)
        guard metadata.isRegularFile, metadata.owner == owner else {
            throw D5EvidenceConfigurationError.invalid
        }
        return try identity(for: file)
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

    fileprivate static func identity(for descriptor: D5FileDescriptor) throws -> D5FileIdentity {
        var value = stat()
        guard fstat(descriptor.rawValue, &value) == 0 else { throw D5EvidenceConfigurationError.invalid }
        return D5FileIdentity(device: value.st_dev, inode: value.st_ino, mode: value.st_mode, owner: value.st_uid)
    }

    fileprivate static func readBody(from descriptor: D5FileDescriptor) throws -> String {
        let maximumBytes = 4_096
        var bytes = [UInt8](repeating: 0, count: maximumBytes)
        var count = 0
        while count < maximumBytes {
            let readCount = bytes.withUnsafeMutableBytes {
                pread(descriptor.rawValue, $0.baseAddress!.advanced(by: count), maximumBytes - count, off_t(count))
            }
            if readCount > 0 { count += readCount; continue }
            if readCount == 0 { break }
            if errno == EINTR { continue }
            throw D5EvidenceConfigurationError.invalid
        }
        guard count < maximumBytes else { throw D5EvidenceConfigurationError.invalid }
        let data = Data(bytes.prefix(count))
        guard let body = String(data: data, encoding: .utf8) else { throw D5EvidenceConfigurationError.invalid }
        return body
    }
}

private final class D5RootAuthority: @unchecked Sendable {
    let allowedPath: String
    let runID: String
    let owner: uid_t
    let directories: [D5FileDescriptor]
    let identities: [D5FileIdentity]
    let marker: D5ValidatedRegularFile
    let output: D5EndpointAuthority
    let startGate: D5EndpointAuthority?
    let continueGate: D5EndpointAuthority?

    init(
        allowedPath: String,
        runID: String,
        owner: uid_t,
        directories: [D5FileDescriptor],
        identities: [D5FileIdentity],
        marker: D5ValidatedRegularFile,
        output: D5EndpointAuthority,
        startGate: D5EndpointAuthority?,
        continueGate: D5EndpointAuthority?
    ) throws {
        self.allowedPath = allowedPath
        self.runID = runID
        self.owner = owner
        self.directories = directories
        self.identities = identities
        self.marker = marker
        self.output = output
        self.startGate = startGate
        self.continueGate = continueGate
    }

    func requireCurrentAuthority() throws {
        guard try zip(directories, identities).allSatisfy({ try D5EvidenceConfiguration.identity(for: $0.0) == $0.1 }),
              try D5EvidenceConfiguration.identity(for: marker.descriptor) == marker.identity,
              try D5EvidenceConfiguration.readBody(from: marker.descriptor) == marker.body
        else { throw D5EvidenceConfigurationError.invalid }
        let allowed = try D5EvidenceConfiguration.openAbsoluteDirectory(allowedPath, owner: owner)
        let runs = try D5EvidenceConfiguration.openDirectory(at: allowed, named: "runs", owner: owner)
        let run = try D5EvidenceConfiguration.openDirectory(at: runs, named: runID, owner: owner)
        let managed = try ["Updates", "Workspace", "Settings"].map { try D5EvidenceConfiguration.openDirectory(at: run, named: $0, owner: owner) }
        let current = [allowed, runs, run] + managed
        let reopenedMarker = try D5EvidenceConfiguration.readRegularFile(at: run, named: ".nusto-d5-evidence-root", owner: owner)
        guard try zip(current, identities).allSatisfy({ try D5EvidenceConfiguration.identity(for: $0.0) == $0.1 }),
              reopenedMarker.identity == marker.identity,
              reopenedMarker.body == marker.body,
              marker.body == runID
        else { throw D5EvidenceConfigurationError.invalid }
        for endpoint in [output, startGate, continueGate].compactMap({ $0 }) {
            let reopenedParent = try D5EvidenceConfiguration.openAbsoluteDirectory(
                endpoint.canonicalParentPath,
                owner: owner
            )
            guard try D5EvidenceConfiguration.identity(for: endpoint.parent) == endpoint.parentIdentity,
                  try D5EvidenceConfiguration.identity(for: reopenedParent) == endpoint.parentIdentity else {
                throw D5EvidenceConfigurationError.invalid
            }
        }
    }

    func withRunRootFileDescriptor<T>(_ body: (Int32) throws -> T) throws -> T { try body(directories[2].rawValue) }

    func withOutputParentFileDescriptor<T>(_ body: (Int32, String) throws -> T) throws -> T {
        try body(output.parent.rawValue, output.leafName)
    }

    func withStartGateParentFileDescriptor<T>(_ body: (Int32, String) throws -> T) throws -> T {
        guard let startGate else { throw D5EvidenceConfigurationError.invalid }
        return try body(startGate.parent.rawValue, startGate.leafName)
    }

    func withContinueGateParentFileDescriptor<T>(_ body: (Int32, String) throws -> T) throws -> T {
        guard let continueGate else { throw D5EvidenceConfigurationError.invalid }
        return try body(continueGate.parent.rawValue, continueGate.leafName)
    }
}

private struct D5EndpointAuthority {
    let parent: D5FileDescriptor
    let parentIdentity: D5FileIdentity
    let canonicalParentPath: String
    let leafName: String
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
    let identity: D5FileIdentity?
}

private struct D5ValidatedRegularFile { let body: String; let identity: D5FileIdentity; let descriptor: D5FileDescriptor }

private struct D5FileIdentity: Hashable { let device: dev_t; let inode: ino_t; let mode: mode_t; let owner: uid_t }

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
