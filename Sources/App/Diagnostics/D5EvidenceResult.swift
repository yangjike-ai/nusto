// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.

#if D5_EVIDENCE_HARNESS
import Darwin
import Foundation

struct D5EvidenceResult: Codable, Equatable, Sendable {
    enum Status: String, Codable, CaseIterable, Sendable {
        case success
        case stagedFailure
        case failure
    }

    enum Disposition: String, Codable, CaseIterable, Sendable {
        case transactionOwner
        case busy
        case ambiguous
        case terminated
        case recovered
        case swept
        case installed
        case invalidScenarioRole
    }

    enum ResidualClass: String, Codable, CaseIterable, Sendable {
        case archive
        case staging
        case installerScript
        case canonicalLock
        case retiredLock
        case candidateLock
        case finalizationJournal
        case legacyJournal
        case quarantine
    }

    struct ResidualMeasurement: Codable, Equatable, Sendable {
        let count: Int
        let bytes: Int64
    }

    struct ResidualInventory: Codable, Equatable, Sendable {
        private let values: [ResidualClass: ResidualMeasurement]

        init(_ values: [ResidualClass: ResidualMeasurement]) {
            self.values = values
        }

        subscript(_ residualClass: ResidualClass) -> ResidualMeasurement? {
            values[residualClass]
        }

        var all: [ResidualClass: ResidualMeasurement] { values }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: D5DynamicCodingKey.self)
            var decoded: [ResidualClass: ResidualMeasurement] = [:]
            for key in container.allKeys {
                guard let residualClass = ResidualClass(rawValue: key.stringValue) else {
                    throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Unknown residual class")
                }
                let measurement = try container.decode(ResidualMeasurement.self, forKey: key)
                guard measurement.count >= 0, measurement.bytes >= 0 else {
                    throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Negative residual measurement")
                }
                decoded[residualClass] = measurement
            }
            values = decoded
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: D5DynamicCodingKey.self)
            for (residualClass, measurement) in values {
                try container.encode(measurement, forKey: D5DynamicCodingKey(residualClass.rawValue))
            }
        }
    }

    struct ConfigurationEcho: Codable, Equatable, Sendable {
        let runRoot: String
        let updatesRoot: String
        let workspaceRoot: String
        let settingsRoot: String
        let output: String
        let startGate: String?
        let continueGate: String?

        init(configuration: D5EvidenceConfiguration) {
            runRoot = configuration.runRoot.path
            updatesRoot = configuration.updatesRoot.path
            workspaceRoot = configuration.workspaceRoot.path
            settingsRoot = configuration.settingsRoot.path
            output = configuration.outputURL.path
            startGate = configuration.startGateURL?.path
            continueGate = configuration.continueGateURL?.path
        }

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case runRoot, updatesRoot, workspaceRoot, settingsRoot, output, startGate, continueGate
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            runRoot = try container.decode(String.self, forKey: .runRoot)
            updatesRoot = try container.decode(String.self, forKey: .updatesRoot)
            workspaceRoot = try container.decode(String.self, forKey: .workspaceRoot)
            settingsRoot = try container.decode(String.self, forKey: .settingsRoot)
            output = try container.decode(String.self, forKey: .output)
            startGate = try container.decodeIfPresent(String.self, forKey: .startGate)
            continueGate = try container.decodeIfPresent(String.self, forKey: .continueGate)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(runRoot, forKey: .runRoot)
            try container.encode(updatesRoot, forKey: .updatesRoot)
            try container.encode(workspaceRoot, forKey: .workspaceRoot)
            try container.encode(settingsRoot, forKey: .settingsRoot)
            try container.encode(output, forKey: .output)
            if let startGate { try container.encode(startGate, forKey: .startGate) } else { try container.encodeNil(forKey: .startGate) }
            if let continueGate { try container.encode(continueGate, forKey: .continueGate) } else { try container.encodeNil(forKey: .continueGate) }
        }
    }

    struct AppIdentity: Codable, Equatable, Sendable {
        let bundleIdentifier: String
        let executablePath: String
        let processIdentity: UpdateProcessIdentity
    }

    struct IsolationAssertions: Codable, Equatable, Sendable {
        let rootValidated: Bool
        let bundleIdentifierValidated: Bool
        let updatesRootIsolated: Bool
        let defaultUpdatesResolverUnused: Bool
        let applicationsDirectoryUntouched: Bool
        let userApplicationSupportUntouched: Bool
        let currentAppBelowRunRoot: Bool
        let stagedAppBelowRunRoot: Bool
        let relaunchExecutableInjected: Bool

        static let isolatedDefaults = Self(
            rootValidated: true,
            bundleIdentifierValidated: true,
            updatesRootIsolated: true,
            defaultUpdatesResolverUnused: true,
            applicationsDirectoryUntouched: true,
            userApplicationSupportUntouched: true,
            currentAppBelowRunRoot: false,
            stagedAppBelowRunRoot: false,
            relaunchExecutableInjected: false
        )
    }

    let schemaVersion: Int
    let runID: UUID
    let scenario: D5EvidenceConfiguration.Scenario
    let role: D5EvidenceConfiguration.Role
    let configuration: ConfigurationEcho
    let app: AppIdentity
    let status: Status
    let transactionID: UUID?
    let targetProcessIdentity: UpdateProcessIdentity?
    let helperProcessIdentity: UpdateProcessIdentity?
    let helperExitStatus: Int32?
    let brokerProcessIdentity: UpdateProcessIdentity?
    let brokerExitStatus: Int32?
    let observedPhase: UpdateTransactionPhase?
    let transactionCount: Int?
    let finalizedObjects: Int?
    let disposition: Disposition?
    let acceptedNames: [String]?
    let preservedNames: [String]?
    let legacyMarkerIdentity: UpdateFilesystemIdentity?
    let ambiguousDeletionCount: Int?
    let sentinelSHA256: [String: String]
    let residuals: ResidualInventory
    let isolation: IsolationAssertions
    let error: String?

    init(
        configuration: D5EvidenceConfiguration,
        app: AppIdentity,
        status: Status,
        transactionID: UUID?,
        targetProcessIdentity: UpdateProcessIdentity?,
        helperProcessIdentity: UpdateProcessIdentity?,
        helperExitStatus: Int32?,
        brokerProcessIdentity: UpdateProcessIdentity? = nil,
        brokerExitStatus: Int32? = nil,
        observedPhase: UpdateTransactionPhase?,
        transactionCount: Int?,
        finalizedObjects: Int?,
        disposition: Disposition?,
        acceptedNames: [String]? = nil,
        preservedNames: [String]? = nil,
        legacyMarkerIdentity: UpdateFilesystemIdentity? = nil,
        ambiguousDeletionCount: Int? = nil,
        sentinelSHA256: [String: String],
        residuals: ResidualInventory,
        isolation: IsolationAssertions,
        error: String?
    ) {
        schemaVersion = 1
        runID = configuration.runID
        scenario = configuration.scenario
        role = configuration.role
        self.configuration = ConfigurationEcho(configuration: configuration)
        self.app = app
        self.status = status
        self.transactionID = transactionID
        self.targetProcessIdentity = targetProcessIdentity
        self.helperProcessIdentity = helperProcessIdentity
        self.helperExitStatus = helperExitStatus
        self.brokerProcessIdentity = brokerProcessIdentity
        self.brokerExitStatus = brokerExitStatus
        self.observedPhase = observedPhase
        self.transactionCount = transactionCount
        self.finalizedObjects = finalizedObjects
        self.disposition = disposition
        self.acceptedNames = acceptedNames
        self.preservedNames = preservedNames
        self.legacyMarkerIdentity = legacyMarkerIdentity
        self.ambiguousDeletionCount = ambiguousDeletionCount
        self.sentinelSHA256 = sentinelSHA256
        self.residuals = residuals
        self.isolation = isolation
        self.error = error
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case schemaVersion, runID, scenario, role, configuration, app, status, transactionID
        case targetProcessIdentity, helperProcessIdentity, helperExitStatus
        case brokerProcessIdentity, brokerExitStatus, observedPhase
        case transactionCount, finalizedObjects, disposition
        case acceptedNames, preservedNames, legacyMarkerIdentity, ambiguousDeletionCount
        case sentinelSHA256, residuals, isolation, error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: container, debugDescription: "Unsupported schema")
        }
        runID = try container.decode(UUID.self, forKey: .runID)
        scenario = try container.decode(D5EvidenceConfiguration.Scenario.self, forKey: .scenario)
        role = try container.decode(D5EvidenceConfiguration.Role.self, forKey: .role)
        configuration = try container.decode(ConfigurationEcho.self, forKey: .configuration)
        app = try container.decode(AppIdentity.self, forKey: .app)
        guard app.processIdentity.pid > 0,
              app.processIdentity.startSeconds > 0,
              app.processIdentity.startMicroseconds < 1_000_000 else {
            throw DecodingError.dataCorruptedError(forKey: .app, in: container, debugDescription: "Invalid process identity")
        }
        status = try container.decode(Status.self, forKey: .status)
        transactionID = try container.decodeIfPresent(UUID.self, forKey: .transactionID)
        targetProcessIdentity = try container.decodeIfPresent(UpdateProcessIdentity.self, forKey: .targetProcessIdentity)
        if let targetProcessIdentity {
            guard D5EvidenceResult.isValid(targetProcessIdentity) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .targetProcessIdentity,
                    in: container,
                    debugDescription: "Invalid target process identity"
                )
            }
        }
        helperProcessIdentity = try container.decodeIfPresent(
            UpdateProcessIdentity.self,
            forKey: .helperProcessIdentity
        )
        if let helperProcessIdentity {
            guard D5EvidenceResult.isValid(helperProcessIdentity) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .helperProcessIdentity,
                    in: container,
                    debugDescription: "Invalid helper process identity"
                )
            }
        }
        helperExitStatus = try container.decodeIfPresent(Int32.self, forKey: .helperExitStatus)
        brokerProcessIdentity = try container.decodeIfPresent(
            UpdateProcessIdentity.self,
            forKey: .brokerProcessIdentity
        )
        if let brokerProcessIdentity {
            guard D5EvidenceResult.isValid(brokerProcessIdentity) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .brokerProcessIdentity,
                    in: container,
                    debugDescription: "Invalid broker process identity"
                )
            }
        }
        brokerExitStatus = try container.decodeIfPresent(Int32.self, forKey: .brokerExitStatus)
        observedPhase = try container.decodeIfPresent(UpdateTransactionPhase.self, forKey: .observedPhase)
        transactionCount = try container.decodeIfPresent(Int.self, forKey: .transactionCount)
        finalizedObjects = try container.decodeIfPresent(Int.self, forKey: .finalizedObjects)
        guard transactionCount.map({ $0 >= 0 }) ?? true,
              finalizedObjects.map({ $0 >= 0 }) ?? true else {
            throw DecodingError.dataCorruptedError(
                forKey: transactionCount.map({ $0 < 0 }) == true ? .transactionCount : .finalizedObjects,
                in: container,
                debugDescription: "Negative recovery measurement"
            )
        }
        disposition = try container.decodeIfPresent(Disposition.self, forKey: .disposition)
        acceptedNames = try container.decodeIfPresent([String].self, forKey: .acceptedNames)
        preservedNames = try container.decodeIfPresent([String].self, forKey: .preservedNames)
        guard Self.isValidSortedNames(acceptedNames, requiresAcceptedGrammar: true),
              Self.isValidSortedNames(preservedNames, requiresAcceptedGrammar: false),
              Set(acceptedNames ?? []).isDisjoint(with: Set(preservedNames ?? [])) else {
            throw DecodingError.dataCorruptedError(
                forKey: .acceptedNames,
                in: container,
                debugDescription: "Invalid evidence names"
            )
        }
        legacyMarkerIdentity = try container.decodeIfPresent(
            UpdateFilesystemIdentity.self,
            forKey: .legacyMarkerIdentity
        )
        guard legacyMarkerIdentity.map({ $0.device > 0 && $0.inode > 0 }) ?? true else {
            throw DecodingError.dataCorruptedError(
                forKey: .legacyMarkerIdentity,
                in: container,
                debugDescription: "Invalid legacy marker identity"
            )
        }
        ambiguousDeletionCount = try container.decodeIfPresent(Int.self, forKey: .ambiguousDeletionCount)
        guard ambiguousDeletionCount.map({ $0 >= 0 }) ?? true else {
            throw DecodingError.dataCorruptedError(
                forKey: .ambiguousDeletionCount,
                in: container,
                debugDescription: "Negative ambiguous deletion count"
            )
        }
        sentinelSHA256 = try container.decode([String: String].self, forKey: .sentinelSHA256)
        guard sentinelSHA256.allSatisfy({ !$0.key.isEmpty && D5EvidenceResult.isLowercaseSHA256($0.value) }) else {
            throw DecodingError.dataCorruptedError(forKey: .sentinelSHA256, in: container, debugDescription: "Invalid sentinel digest")
        }
        residuals = try container.decode(ResidualInventory.self, forKey: .residuals)
        isolation = try container.decode(IsolationAssertions.self, forKey: .isolation)
        error = try container.decodeIfPresent(String.self, forKey: .error)
        try validateLegacyFields(container: container)
        try validateSuccessfulInstallFields(container: container)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(runID, forKey: .runID)
        try container.encode(scenario, forKey: .scenario)
        try container.encode(role, forKey: .role)
        try container.encode(configuration, forKey: .configuration)
        try container.encode(app, forKey: .app)
        try container.encode(status, forKey: .status)
        if let transactionID { try container.encode(transactionID, forKey: .transactionID) } else { try container.encodeNil(forKey: .transactionID) }
        if let targetProcessIdentity { try container.encode(targetProcessIdentity, forKey: .targetProcessIdentity) } else { try container.encodeNil(forKey: .targetProcessIdentity) }
        if let helperProcessIdentity { try container.encode(helperProcessIdentity, forKey: .helperProcessIdentity) } else { try container.encodeNil(forKey: .helperProcessIdentity) }
        if let helperExitStatus { try container.encode(helperExitStatus, forKey: .helperExitStatus) } else { try container.encodeNil(forKey: .helperExitStatus) }
        if let brokerProcessIdentity { try container.encode(brokerProcessIdentity, forKey: .brokerProcessIdentity) } else { try container.encodeNil(forKey: .brokerProcessIdentity) }
        if let brokerExitStatus { try container.encode(brokerExitStatus, forKey: .brokerExitStatus) } else { try container.encodeNil(forKey: .brokerExitStatus) }
        if let observedPhase { try container.encode(observedPhase, forKey: .observedPhase) } else { try container.encodeNil(forKey: .observedPhase) }
        if let transactionCount { try container.encode(transactionCount, forKey: .transactionCount) } else { try container.encodeNil(forKey: .transactionCount) }
        if let finalizedObjects { try container.encode(finalizedObjects, forKey: .finalizedObjects) } else { try container.encodeNil(forKey: .finalizedObjects) }
        if let disposition { try container.encode(disposition, forKey: .disposition) } else { try container.encodeNil(forKey: .disposition) }
        if let acceptedNames { try container.encode(acceptedNames, forKey: .acceptedNames) } else { try container.encodeNil(forKey: .acceptedNames) }
        if let preservedNames { try container.encode(preservedNames, forKey: .preservedNames) } else { try container.encodeNil(forKey: .preservedNames) }
        if let legacyMarkerIdentity { try container.encode(legacyMarkerIdentity, forKey: .legacyMarkerIdentity) } else { try container.encodeNil(forKey: .legacyMarkerIdentity) }
        if let ambiguousDeletionCount { try container.encode(ambiguousDeletionCount, forKey: .ambiguousDeletionCount) } else { try container.encodeNil(forKey: .ambiguousDeletionCount) }
        try container.encode(sentinelSHA256, forKey: .sentinelSHA256)
        try container.encode(residuals, forKey: .residuals)
        try container.encode(isolation, forKey: .isolation)
        if let error { try container.encode(error, forKey: .error) } else { try container.encodeNil(forKey: .error) }
    }

    private static func isLowercaseSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    private static func isValid(_ identity: UpdateProcessIdentity) -> Bool {
        identity.pid > 0 && identity.startSeconds > 0 && identity.startMicroseconds < 1_000_000
    }

    private enum LegacyAcceptedKind: Hashable {
        case download
        case stagingVersion
        case installerScript
    }

    private static func isValidSortedNames(
        _ names: [String]?,
        requiresAcceptedGrammar: Bool
    ) -> Bool {
        guard let names else { return true }
        guard names == names.sorted(), Set(names).count == names.count else { return false }
        return names.allSatisfy { name in
            guard !name.isEmpty,
                  name.utf8.count <= 1_024,
                  !name.unicodeScalars.contains(where: { $0.value == 0 || $0.value < 32 }) else {
                return false
            }
            let components = name.split(separator: "/", omittingEmptySubsequences: false)
            guard components.count == 2
                && (components[0] == "Downloads" || components[0] == "Staging")
                && !components[1].isEmpty
                && components[1] != "."
                && components[1] != ".." else {
                return false
            }
            return !requiresAcceptedGrammar || legacyAcceptedKind(name) != nil
        }
    }

    private static func legacyAcceptedKind(_ name: String) -> LegacyAcceptedKind? {
        let components = name.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 2 else { return nil }
        let leaf = String(components[1])
        if components[0] == "Downloads" {
            return UUID(uuidString: leaf)?.uuidString == leaf ? .download : nil
        }
        guard components[0] == "Staging" else { return nil }
        if safeVersion(leaf) { return .stagingVersion }
        let prefix = "install-"
        let suffix = ".zsh"
        guard leaf.hasPrefix(prefix), leaf.hasSuffix(suffix) else { return nil }
        let version = String(leaf.dropFirst(prefix.count).dropLast(suffix.count))
        return safeVersion(version) ? .installerScript : nil
    }

    private static func safeVersion(_ value: String) -> Bool {
        value.contains(".")
            && value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && $0.unicodeScalars.allSatisfy { (48...57).contains($0.value) }
            }
    }

    private func validateLegacyFields(
        container: KeyedDecodingContainer<CodingKeys>
    ) throws {
        let requiresCompletedLegacySweep = scenario == .legacySweep
            && role == .sweep
            && status == .success
        guard (disposition == .swept) == requiresCompletedLegacySweep else {
            throw DecodingError.dataCorruptedError(
                forKey: .disposition,
                in: container,
                debugDescription: "Legacy sweep disposition mismatch"
            )
        }
        if requiresCompletedLegacySweep {
            guard let acceptedNames,
                  let preservedNames,
                  !acceptedNames.isEmpty,
                  !preservedNames.isEmpty,
                  let legacyMarkerIdentity,
                  legacyMarkerIdentity.device > 0,
                  legacyMarkerIdentity.inode > 0,
                  ambiguousDeletionCount == 0,
                  finalizedObjects == acceptedNames.count,
                  Set(acceptedNames.compactMap(Self.legacyAcceptedKind))
                    == Set([.download, .stagingVersion, .installerScript]),
                  Set(sentinelSHA256.keys) == Set(preservedNames),
                  error == nil else {
                throw DecodingError.dataCorruptedError(
                    forKey: .acceptedNames,
                    in: container,
                    debugDescription: "Incomplete legacy sweep evidence"
                )
            }
        } else if acceptedNames != nil
            || preservedNames != nil
            || legacyMarkerIdentity != nil
            || ambiguousDeletionCount != nil {
            throw DecodingError.dataCorruptedError(
                forKey: .acceptedNames,
                in: container,
                debugDescription: "Legacy fields outside completed sweep"
            )
        }
    }

    private func validateSuccessfulInstallFields(
        container: KeyedDecodingContainer<CodingKeys>
    ) throws {
        let completedInstall = scenario == .successfulInstall
            && role == .install
            && status == .success
        guard (disposition == .installed) == completedInstall else {
            throw DecodingError.dataCorruptedError(
                forKey: .disposition,
                in: container,
                debugDescription: "Successful install disposition mismatch"
            )
        }
        if completedInstall {
            let allIsolationAssertions = [
                isolation.rootValidated,
                isolation.bundleIdentifierValidated,
                isolation.updatesRootIsolated,
                isolation.defaultUpdatesResolverUnused,
                isolation.applicationsDirectoryUntouched,
                isolation.userApplicationSupportUntouched,
                isolation.currentAppBelowRunRoot,
                isolation.stagedAppBelowRunRoot,
                isolation.relaunchExecutableInjected,
            ]
            guard transactionID != nil,
                  targetProcessIdentity != nil,
                  helperProcessIdentity != nil,
                  helperExitStatus == 0,
                  brokerProcessIdentity != nil,
                  brokerExitStatus == 0,
                  observedPhase == .installing,
                  transactionCount == 1,
                  finalizedObjects != nil,
                  sentinelSHA256.isEmpty,
                  Set(residuals.all.keys) == Set(ResidualClass.allCases),
                  residuals.all.values.allSatisfy({ $0.count == 0 && $0.bytes == 0 }),
                  allIsolationAssertions.allSatisfy({ $0 }),
                  acceptedNames == nil,
                  preservedNames == nil,
                  legacyMarkerIdentity == nil,
                  ambiguousDeletionCount == nil,
                  error == nil else {
                throw DecodingError.dataCorruptedError(
                    forKey: .disposition,
                    in: container,
                    debugDescription: "Incomplete successful install evidence"
                )
            }
        } else if scenario == .successfulInstall && role == .install {
            let helperPairIsComplete = (helperProcessIdentity == nil) == (helperExitStatus == nil)
            let brokerPairIsComplete = (brokerProcessIdentity == nil) == (brokerExitStatus == nil)
            guard helperPairIsComplete,
                  brokerPairIsComplete,
                  helperProcessIdentity == nil || brokerProcessIdentity != nil else {
                throw DecodingError.dataCorruptedError(
                    forKey: .helperProcessIdentity,
                    in: container,
                    debugDescription: "Incomplete install process evidence"
                )
            }
        } else {
            guard helperProcessIdentity == nil,
                  helperExitStatus == nil,
                  brokerProcessIdentity == nil,
                  brokerExitStatus == nil else {
                throw DecodingError.dataCorruptedError(
                    forKey: .helperProcessIdentity,
                    in: container,
                    debugDescription: "Install process evidence outside install role"
                )
            }
        }
        if !completedInstall, scenario != .successfulInstall || role != .install {
            guard residuals.all.isEmpty,
                  !isolation.currentAppBelowRunRoot,
                  !isolation.stagedAppBelowRunRoot,
                  !isolation.relaunchExecutableInjected else {
                throw DecodingError.dataCorruptedError(
                    forKey: .residuals,
                    in: container,
                    debugDescription: "Install-only evidence outside install role"
                )
            }
        }
    }
}

enum D5EvidenceResultStore {
    static let maximumResultBytes = 1_048_576

    static func publish(
        _ result: D5EvidenceResult,
        configuration: D5EvidenceConfiguration
    ) throws {
        try requireExpectedConfiguration(result, configuration: configuration)
        try configuration.withOutputParentFileDescriptor { parentDescriptor, outputName in
            try publish(
                result,
                parentDescriptor: parentDescriptor,
                outputName: outputName,
                beforeRename: nil
            )
        }
    }

    static func publish(
        _ result: D5EvidenceResult,
        to outputURL: URL,
        beforeRename: (() throws -> Void)? = nil
    ) throws {
        let parent = try D5ResultFileDescriptor.openDirectory(outputURL.deletingLastPathComponent())
        try publish(
            result,
            parentDescriptor: parent.rawValue,
            outputName: try canonicalLeafName(outputURL),
            beforeRename: beforeRename
        )
    }

    static func load(configuration: D5EvidenceConfiguration) throws -> D5EvidenceResult {
        try configuration.withOutputParentFileDescriptor { parentDescriptor, outputName in
            let result = try load(parentDescriptor: parentDescriptor, outputName: outputName)
            try requireExpectedConfiguration(result, configuration: configuration)
            return result
        }
    }

    static func loadOwnerSibling(configuration: D5EvidenceConfiguration) throws -> D5EvidenceResult {
        try configuration.withOutputParentFileDescriptor { parentDescriptor, _ in
            let result = try load(parentDescriptor: parentDescriptor, outputName: "owner.json")
            let expectedOwnerOutput = configuration.outputURL.deletingLastPathComponent()
                .appendingPathComponent("owner.json").path
            let echo = result.configuration
            guard result.runID == configuration.runID,
                  result.scenario == configuration.scenario,
                  result.role == .owner,
                  echo.runRoot == configuration.runRoot.path,
                  echo.updatesRoot == configuration.updatesRoot.path,
                  echo.workspaceRoot == configuration.workspaceRoot.path,
                  echo.settingsRoot == configuration.settingsRoot.path,
                  echo.output == expectedOwnerOutput,
                  echo.startGate == configuration.startGateURL?.path,
                  echo.continueGate == configuration.continueGateURL?.path,
                  result.app.bundleIdentifier == D5EvidenceConfiguration.requiredBundleIdentifier
            else { throw D5EvidenceResultStoreError.invalid }
            return result
        }
    }

    static func load(_ outputURL: URL) throws -> D5EvidenceResult {
        let parent = try D5ResultFileDescriptor.openDirectory(outputURL.deletingLastPathComponent())
        return try load(
            parentDescriptor: parent.rawValue,
            outputName: try canonicalLeafName(outputURL)
        )
    }

    private static func publish(
        _ result: D5EvidenceResult,
        parentDescriptor: Int32,
        outputName: String,
        beforeRename: (() throws -> Void)?
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(result)
        guard data.count <= maximumResultBytes, try decodeStrict(data) == result else {
            throw D5EvidenceResultStoreError.invalid
        }
        try requireCanonicalLeafName(outputName)
        let temporaryName = ".d5-result-\(UUID().uuidString.lowercased()).tmp"
        let raw = temporaryName.withCString {
            openat(parentDescriptor, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(S_IRUSR | S_IWUSR))
        }
        guard raw >= 0 else { throw D5EvidenceResultStoreError.filesystem(errno) }
        let file = D5ResultFileDescriptor(raw)
        var renamed = false
        defer {
            if !renamed { temporaryName.withCString { _ = unlinkat(parentDescriptor, $0, 0) } }
        }
        try requireOwnedRegularFile(file.rawValue)
        try writeAll(data, to: file.rawValue)
        guard fsync(file.rawValue) == 0 else { throw D5EvidenceResultStoreError.filesystem(errno) }
        try beforeRename?()
        let renameResult = temporaryName.withCString { temporary in
            outputName.withCString { output in
                renameatx_np(parentDescriptor, temporary, parentDescriptor, output, UInt32(RENAME_EXCL))
            }
        }
        guard renameResult == 0 else { throw D5EvidenceResultStoreError.filesystem(errno) }
        renamed = true
        guard fsync(parentDescriptor) == 0 else { throw D5EvidenceResultStoreError.filesystem(errno) }
    }

    private static func load(parentDescriptor: Int32, outputName: String) throws -> D5EvidenceResult {
        try requireCanonicalLeafName(outputName)
        let raw = outputName.withCString {
            openat(parentDescriptor, $0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        }
        guard raw >= 0 else { throw D5EvidenceResultStoreError.filesystem(errno) }
        let file = D5ResultFileDescriptor(raw)
        try requireOwnedRegularFile(file.rawValue)
        var metadata = stat()
        guard fstat(file.rawValue, &metadata) == 0,
              metadata.st_size >= 0,
              metadata.st_size <= maximumResultBytes else {
            throw D5EvidenceResultStoreError.invalid
        }
        let result = try decodeStrict(readExactly(from: file.rawValue, count: Int(metadata.st_size)))
        try requireCurrentOwnedRegularFile(
            file.rawValue,
            parentDescriptor: parentDescriptor,
            name: outputName
        )
        return result
    }

    private static func decodeStrict(_ data: Data) throws -> D5EvidenceResult {
        guard let top = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw D5EvidenceResultStoreError.invalid
        }
        try requireKeys(top, exactly: ["schemaVersion", "runID", "scenario", "role", "configuration", "app", "status", "transactionID", "targetProcessIdentity", "helperProcessIdentity", "helperExitStatus", "brokerProcessIdentity", "brokerExitStatus", "observedPhase", "transactionCount", "finalizedObjects", "disposition", "acceptedNames", "preservedNames", "legacyMarkerIdentity", "ambiguousDeletionCount", "sentinelSHA256", "residuals", "isolation", "error"])
        try requireObject(top, key: "configuration", keys: ["runRoot", "updatesRoot", "workspaceRoot", "settingsRoot", "output", "startGate", "continueGate"])
        try requireObject(top, key: "app", keys: ["bundleIdentifier", "executablePath", "processIdentity"])
        let app = try object(top, key: "app")
        try requireObject(app, key: "processIdentity", keys: ["pid", "startSeconds", "startMicroseconds"])
        if !(top["targetProcessIdentity"] is NSNull) {
            try requireObject(top, key: "targetProcessIdentity", keys: ["pid", "startSeconds", "startMicroseconds"])
        }
        if !(top["helperProcessIdentity"] is NSNull) {
            try requireObject(top, key: "helperProcessIdentity", keys: ["pid", "startSeconds", "startMicroseconds"])
        }
        if !(top["brokerProcessIdentity"] is NSNull) {
            try requireObject(top, key: "brokerProcessIdentity", keys: ["pid", "startSeconds", "startMicroseconds"])
        }
        if !(top["legacyMarkerIdentity"] is NSNull) {
            try requireObject(top, key: "legacyMarkerIdentity", keys: ["device", "inode"])
        }
        try requireObject(top, key: "isolation", keys: ["rootValidated", "bundleIdentifierValidated", "updatesRootIsolated", "defaultUpdatesResolverUnused", "applicationsDirectoryUntouched", "userApplicationSupportUntouched", "currentAppBelowRunRoot", "stagedAppBelowRunRoot", "relaunchExecutableInjected"])
        let residuals = try object(top, key: "residuals")
        for (key, value) in residuals {
            guard D5EvidenceResult.ResidualClass(rawValue: key) != nil,
                  let measurement = value as? [String: Any] else { throw D5EvidenceResultStoreError.invalid }
            try requireKeys(measurement, exactly: ["count", "bytes"])
        }
        guard top["sentinelSHA256"] is [String: Any] else { throw D5EvidenceResultStoreError.invalid }
        return try JSONDecoder().decode(D5EvidenceResult.self, from: data)
    }

    private static func requireObject(_ parent: [String: Any], key: String, keys: Set<String>) throws {
        try requireKeys(try object(parent, key: key), exactly: keys)
    }

    private static func object(_ parent: [String: Any], key: String) throws -> [String: Any] {
        guard let value = parent[key] as? [String: Any] else { throw D5EvidenceResultStoreError.invalid }
        return value
    }

    private static func requireKeys(_ object: [String: Any], exactly keys: Set<String>) throws {
        guard Set(object.keys) == keys else { throw D5EvidenceResultStoreError.invalid }
    }

    private static func requireExpectedConfiguration(
        _ result: D5EvidenceResult,
        configuration: D5EvidenceConfiguration
    ) throws {
        guard result.runID == configuration.runID,
              result.scenario == configuration.scenario,
              result.role == configuration.role,
              result.configuration == D5EvidenceResult.ConfigurationEcho(configuration: configuration)
        else { throw D5EvidenceResultStoreError.invalid }
    }

    private static func canonicalLeafName(_ url: URL) throws -> String {
        let name = url.lastPathComponent
        guard url.isFileURL else { throw D5EvidenceResultStoreError.invalid }
        try requireCanonicalLeafName(name)
        return name
    }

    private static func requireCanonicalLeafName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
            throw D5EvidenceResultStoreError.invalid
        }
    }

    private static func requireOwnedRegularFile(_ descriptor: Int32) throws {
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              metadata.st_uid == getuid() else { throw D5EvidenceResultStoreError.invalid }
    }

    private static func requireCurrentOwnedRegularFile(
        _ descriptor: Int32,
        parentDescriptor: Int32,
        name: String
    ) throws {
        var descriptorMetadata = stat()
        var pathMetadata = stat()
        guard fstat(descriptor, &descriptorMetadata) == 0,
              name.withCString({ fstatat(parentDescriptor, $0, &pathMetadata, AT_SYMLINK_NOFOLLOW) }) == 0,
              descriptorMetadata.st_dev == pathMetadata.st_dev,
              descriptorMetadata.st_ino == pathMetadata.st_ino,
              (pathMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              pathMetadata.st_uid == getuid() else {
            throw D5EvidenceResultStoreError.invalid
        }
    }

    private static func writeAll(_ data: Data, to descriptor: Int32) throws {
        var offset = 0
        while offset < data.count {
            let written = data.withUnsafeBytes { bytes in
                write(descriptor, bytes.baseAddress!.advanced(by: offset), data.count - offset)
            }
            if written > 0 { offset += written; continue }
            if written < 0, errno == EINTR { continue }
            throw D5EvidenceResultStoreError.filesystem(errno)
        }
    }

    private static func readExactly(from descriptor: Int32, count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let readCount = bytes.withUnsafeMutableBytes { buffer in
                pread(descriptor, buffer.baseAddress!.advanced(by: offset), count - offset, off_t(offset))
            }
            if readCount > 0 { offset += readCount; continue }
            if readCount < 0, errno == EINTR { continue }
            throw D5EvidenceResultStoreError.invalid
        }
        var extra: UInt8 = 0
        guard pread(descriptor, &extra, 1, off_t(count)) == 0 else { throw D5EvidenceResultStoreError.invalid }
        return Data(bytes)
    }
}

private struct D5DynamicCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(_ stringValue: String) { self.stringValue = stringValue }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { return nil }
}

private final class D5ResultFileDescriptor {
    let rawValue: Int32
    init(_ rawValue: Int32) { self.rawValue = rawValue }
    deinit { close(rawValue) }

    static func openDirectory(_ url: URL) throws -> D5ResultFileDescriptor {
        let path = url.path
        guard url.isFileURL, path.hasPrefix("/"), !path.contains("//"),
              path.split(separator: "/").allSatisfy({ $0 != "." && $0 != ".." }) else {
            throw D5EvidenceResultStoreError.invalid
        }
        let rootRaw = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootRaw >= 0 else { throw D5EvidenceResultStoreError.filesystem(errno) }
        var directory = D5ResultFileDescriptor(rootRaw)
        for component in path.split(separator: "/") {
            let raw = String(component).withCString {
                openat(directory.rawValue, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard raw >= 0 else { throw D5EvidenceResultStoreError.filesystem(errno) }
            directory = D5ResultFileDescriptor(raw)
        }
        var metadata = stat()
        guard fstat(directory.rawValue, &metadata) == 0,
              (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              metadata.st_uid == getuid() else { throw D5EvidenceResultStoreError.invalid }
        return directory
    }
}

private enum D5EvidenceResultStoreError: Error {
    case invalid
    case filesystem(Int32)
}
#endif
