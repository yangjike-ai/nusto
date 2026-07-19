// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.

#if D5_EVIDENCE_HARNESS
import Darwin
import Foundation
import XCTest
@testable import Nusto

final class D5EvidenceHarnessTests: XCTestCase {
    func testEvidenceResultRoundTripsEveryClosedFieldAndExactConfigurationEcho() throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }
        let transactionID = UUID(uuidString: "A9913505-DCD1-47CE-A70A-D6A92D96E913")!
        let result = fixture.result(
            status: .success,
            transactionID: transactionID,
            disposition: .transactionOwner,
            sentinels: ["unrelated.bin": String(repeating: "a", count: 64)],
            residuals: .init([
                .archive: .init(count: 2, bytes: 41),
                .quarantine: .init(count: 1, bytes: 7),
            ]),
            error: nil
        )

        XCTAssertEqual(D5EvidenceResult.Status.allCases, [.success, .stagedFailure, .failure])
        XCTAssertEqual(
            D5EvidenceResult.Disposition.allCases,
            [.transactionOwner, .busy, .ambiguous, .terminated, .recovered, .swept, .installed, .invalidScenarioRole]
        )
        XCTAssertEqual(
            D5EvidenceResult.ResidualClass.allCases,
            [.archive, .staging, .installerScript, .canonicalLock, .retiredLock, .candidateLock,
             .finalizationJournal, .legacyJournal, .quarantine]
        )
        XCTAssertEqual(result.schemaVersion, 1)
        XCTAssertEqual(result.runID, fixture.configuration.runID)
        XCTAssertEqual(result.scenario, fixture.configuration.scenario)
        XCTAssertEqual(result.role, fixture.configuration.role)
        XCTAssertEqual(result.configuration.runRoot, fixture.runRoot.path)
        XCTAssertEqual(result.configuration.updatesRoot, fixture.runRoot.appendingPathComponent("Updates").path)
        XCTAssertEqual(result.configuration.workspaceRoot, fixture.runRoot.appendingPathComponent("Workspace").path)
        XCTAssertEqual(result.configuration.settingsRoot, fixture.runRoot.appendingPathComponent("Settings").path)
        XCTAssertEqual(result.configuration.output, fixture.outputURL.path)
        XCTAssertEqual(result.configuration.startGate, fixture.startGateURL.path)
        XCTAssertEqual(result.configuration.continueGate, fixture.continueGateURL.path)
        XCTAssertEqual(result.app.processIdentity, UpdateProcessIdentity(pid: 991, startSeconds: 123, startMicroseconds: 456))
        XCTAssertEqual(result.transactionID, transactionID)
        XCTAssertEqual(result.disposition, .transactionOwner)
        XCTAssertEqual(result.sentinelSHA256["unrelated.bin"], String(repeating: "a", count: 64))
        XCTAssertEqual(result.residuals[.archive], .init(count: 2, bytes: 41))
        XCTAssertTrue(result.isolation.defaultUpdatesResolverUnused)

        try D5EvidenceResultStore.publish(result, to: fixture.outputURL)
        XCTAssertEqual(try D5EvidenceResultStore.load(fixture.outputURL), result)
    }

    func testEvidenceResultPublishesExactlyOnceWithoutOverwriting() throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }
        let result = fixture.result()

        try D5EvidenceResultStore.publish(result, to: fixture.outputURL)
        let original = try Data(contentsOf: fixture.outputURL)
        XCTAssertThrowsError(try D5EvidenceResultStore.publish(result, to: fixture.outputURL))
        XCTAssertEqual(try Data(contentsOf: fixture.outputURL), original)
    }

    func testEvidenceResultFailureBeforeRenameLeavesNoAuthoritativeOutput() throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }

        XCTAssertThrowsError(try D5EvidenceResultStore.publish(
            fixture.result(),
            to: fixture.outputURL,
            beforeRename: { throw D5InjectedPublicationFailure() }
        ))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.outputURL.path))
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: fixture.outputURL.deletingLastPathComponent().path),
            []
        )
    }

    func testEvidenceResultLoadRejectsUnknownMissingAndInvalidClosedFields() throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }
        let valid = try fixture.encodedResultObject()

        var mutations: [[String: Any]] = []
        var unknownTop = valid
        unknownTop["surprise"] = true
        mutations.append(unknownTop)
        var missingTop = valid
        missingTop.removeValue(forKey: "error")
        mutations.append(missingTop)
        var wrongSchema = valid
        wrongSchema["schemaVersion"] = 2
        mutations.append(wrongSchema)
        var unknownStatus = valid
        unknownStatus["status"] = "almostSuccess"
        mutations.append(unknownStatus)
        var unknownDisposition = valid
        unknownDisposition["disposition"] = "maybeOwner"
        mutations.append(unknownDisposition)
        var nestedUnknown = valid
        var app = nestedUnknown["app"] as! [String: Any]
        app["surprise"] = true
        nestedUnknown["app"] = app
        mutations.append(nestedUnknown)
        var missingNested = valid
        var configuration = missingNested["configuration"] as! [String: Any]
        configuration.removeValue(forKey: "updatesRoot")
        missingNested["configuration"] = configuration
        mutations.append(missingNested)
        var unknownResidual = valid
        unknownResidual["residuals"] = ["other": ["count": 0, "bytes": 0]]
        mutations.append(unknownResidual)

        for (index, mutation) in mutations.enumerated() {
            let url = fixture.outputURL.deletingLastPathComponent().appendingPathComponent("invalid-\(index).json")
            try JSONSerialization.data(withJSONObject: mutation, options: [.sortedKeys]).write(to: url)
            XCTAssertThrowsError(try D5EvidenceResultStore.load(url), "mutation \(index)")
        }
    }

    func testEvidenceResultLoadAllowsDynamicSentinelKeysButRejectsUnknownResidualMeasurementKeys() throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }
        var object = try fixture.encodedResultObject()
        object["sentinelSHA256"] = ["driver-defined/sentinel": String(repeating: "b", count: 64)]
        let dynamicURL = fixture.outputURL.deletingLastPathComponent().appendingPathComponent("dynamic.json")
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: dynamicURL)
        XCTAssertEqual(
            try D5EvidenceResultStore.load(dynamicURL).sentinelSHA256["driver-defined/sentinel"],
            String(repeating: "b", count: 64)
        )

        object["residuals"] = ["archive": ["count": 0, "bytes": 0, "surprise": 1]]
        let invalidURL = fixture.outputURL.deletingLastPathComponent().appendingPathComponent("invalid-measurement.json")
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: invalidURL)
        XCTAssertThrowsError(try D5EvidenceResultStore.load(invalidURL))
    }

    func testEvidenceResultLoadRejectsInvalidDigestNegativeResidualAndInvalidPID() throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }
        let valid = try fixture.encodedResultObject()
        var mutations: [[String: Any]] = []
        var badDigest = valid
        badDigest["sentinelSHA256"] = ["sentinel": "ABC"]
        mutations.append(badDigest)
        var negativeResidual = valid
        negativeResidual["residuals"] = ["archive": ["count": -1, "bytes": 0]]
        mutations.append(negativeResidual)
        var invalidPID = valid
        var app = invalidPID["app"] as! [String: Any]
        var process = app["processIdentity"] as! [String: Any]
        process["pid"] = 0
        app["processIdentity"] = process
        invalidPID["app"] = app
        mutations.append(invalidPID)
        var invalidStart = valid
        app = invalidStart["app"] as! [String: Any]
        process = app["processIdentity"] as! [String: Any]
        process["startSeconds"] = 0
        app["processIdentity"] = process
        invalidStart["app"] = app
        mutations.append(invalidStart)
        var invalidMicroseconds = valid
        app = invalidMicroseconds["app"] as! [String: Any]
        process = app["processIdentity"] as! [String: Any]
        process["startMicroseconds"] = 1_000_000
        app["processIdentity"] = process
        invalidMicroseconds["app"] = app
        mutations.append(invalidMicroseconds)

        for (index, mutation) in mutations.enumerated() {
            let url = fixture.outputURL.deletingLastPathComponent().appendingPathComponent("semantic-\(index).json")
            try JSONSerialization.data(withJSONObject: mutation, options: [.sortedKeys]).write(to: url)
            XCTAssertThrowsError(try D5EvidenceResultStore.load(url), "mutation \(index)")
        }
    }

    func testEvidenceResultPublishRejectsSemanticallyInvalidConstructedResult() throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }
        let invalid = fixture.result(sentinels: ["sentinel": "ABC"])

        XCTAssertThrowsError(try D5EvidenceResultStore.publish(invalid, to: fixture.outputURL))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.outputURL.path))
    }

    func testEvidenceResultLoadRejectsSymlinkDirectoryAndOversizedFile() throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }
        let target = fixture.outputURL.deletingLastPathComponent().appendingPathComponent("target.json")
        try Data("{}".utf8).write(to: target)
        let symlink = fixture.outputURL.deletingLastPathComponent().appendingPathComponent("symlink.json")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: target)
        XCTAssertThrowsError(try D5EvidenceResultStore.load(symlink))

        let directory = fixture.outputURL.deletingLastPathComponent().appendingPathComponent("directory.json", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        XCTAssertThrowsError(try D5EvidenceResultStore.load(directory))

        let oversized = fixture.outputURL.deletingLastPathComponent().appendingPathComponent("oversized.json")
        try Data(repeating: 0x20, count: D5EvidenceResultStore.maximumResultBytes + 1).write(to: oversized)
        XCTAssertThrowsError(try D5EvidenceResultStore.load(oversized))
    }

    func testEvidenceDispatcherExhaustivelyStagesLegalPairsAndRejectsIllegalPairs() async throws {
        let legal: [D5EvidenceConfiguration.Scenario: Set<D5EvidenceConfiguration.Role>] = [
            .dualInstance: [.owner, .contender],
            .interruptedDownload: [.owner, .terminator, .recovery],
            .interruptedStaging: [.owner, .terminator, .recovery],
            .legacySweep: [.sweep],
            .successfulInstall: [.install],
        ]

        let roles: [D5EvidenceConfiguration.Role] = [.owner, .contender, .terminator, .recovery, .sweep, .install]
        for scenario in D5EvidenceConfiguration.Scenario.allCases {
            for role in roles {
                let fixture = try D5HarnessFixture.make(scenario: scenario, role: role)
                defer { fixture.remove() }
                let result = await D5EvidenceHarness.run(configuration: fixture.configuration)
                XCTAssertEqual(result.configuration.updatesRoot, fixture.configuration.updatesRoot.path)
                XCTAssertTrue(result.isolation.defaultUpdatesResolverUnused)
                if legal[scenario, default: []].contains(role) {
                    XCTAssertEqual(result.status, .stagedFailure, "\(scenario)/\(role)")
                    XCTAssertNil(result.disposition, "\(scenario)/\(role)")
                    XCTAssertEqual(result.error, "scenario role staged: \(scenario.rawValue)/\(role.rawValue)")
                } else {
                    XCTAssertEqual(result.status, .failure, "\(scenario)/\(role)")
                    XCTAssertEqual(result.disposition, .invalidScenarioRole, "\(scenario)/\(role)")
                    XCTAssertEqual(result.error, "invalid scenario role: \(scenario.rawValue)/\(role.rawValue)")
                }
            }
        }
    }

    func testEvidenceApplicationOperationRunsDispatcherPublishesResultAndReturnsClosedFailure() async throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }

        let status = await D5EvidenceHarness.execute(configuration: fixture.configuration)

        XCTAssertEqual(status, D5EvidenceHarness.scenarioFailureExitStatus)
        let result = try D5EvidenceResultStore.load(fixture.outputURL)
        XCTAssertEqual(result.status, .stagedFailure)
        XCTAssertEqual(result.scenario, .dualInstance)
        XCTAssertEqual(result.role, .owner)
    }

    func testEvidenceApplicationOperationReturnsZeroOnlyAfterPublishingSuccessExactlyOnce() async throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }
        var runCalls = 0
        var publishCalls = 0
        let expected = fixture.result(status: .success, error: nil)

        let status = await D5EvidenceHarness.execute(
            configuration: fixture.configuration,
            run: { _ in runCalls += 1; return expected },
            publish: { result, configuration in
                publishCalls += 1
                try D5EvidenceResultStore.publish(result, configuration: configuration)
            }
        )

        XCTAssertEqual(status, 0)
        XCTAssertEqual(runCalls, 1)
        XCTAssertEqual(publishCalls, 1)
        XCTAssertEqual(try D5EvidenceResultStore.load(fixture.outputURL), expected)
    }

    func testEvidenceApplicationOperationReturnsNonzeroForSemanticFailureAndPublishFailure() async throws {
        let invalidFixture = try D5HarnessFixture.make(scenario: .dualInstance, role: .recovery)
        defer { invalidFixture.remove() }
        let invalidStatus = await D5EvidenceHarness.execute(configuration: invalidFixture.configuration)
        XCTAssertEqual(invalidStatus, D5EvidenceHarness.scenarioFailureExitStatus)
        XCTAssertEqual(try D5EvidenceResultStore.load(invalidFixture.outputURL).status, .failure)

        let publishFixture = try D5HarnessFixture.make()
        defer { publishFixture.remove() }
        let original = Data("existing-authoritative-result".utf8)
        try original.write(to: publishFixture.outputURL)
        let publishStatus = await D5EvidenceHarness.execute(configuration: publishFixture.configuration)
        XCTAssertEqual(publishStatus, D5EvidenceHarness.publicationFailureExitStatus)
        XCTAssertEqual(try Data(contentsOf: publishFixture.outputURL), original)
    }

    func testAuthorityBoundPublishRejectsReplacedRunRootWithoutLeavingOutputOrTemp() throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }
        let displaced = fixture.allowedRoot.appendingPathComponent("displaced-run", isDirectory: true)
        try FileManager.default.moveItem(at: fixture.runRoot, to: displaced)
        try D5HarnessFixture.createRunDirectories(at: fixture.runRoot)

        XCTAssertThrowsError(try D5EvidenceResultStore.publish(fixture.result(), configuration: fixture.configuration))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.outputURL.path))
        XCTAssertEqual(try D5HarnessFixture.temporaryResultFiles(in: displaced.appendingPathComponent("Output")), [])
        XCTAssertEqual(try D5HarnessFixture.temporaryResultFiles(in: fixture.runRoot.appendingPathComponent("Output")), [])
    }

    func testAuthorityBoundPublishRejectsReplacedOutputDirectoryWithoutLeavingOutputOrTemp() throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }
        let outputDirectory = fixture.runRoot.appendingPathComponent("Output", isDirectory: true)
        let displaced = fixture.runRoot.appendingPathComponent("Output-old", isDirectory: true)
        try FileManager.default.moveItem(at: outputDirectory, to: displaced)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: false)

        XCTAssertThrowsError(try D5EvidenceResultStore.publish(fixture.result(), configuration: fixture.configuration))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.outputURL.path))
        XCTAssertEqual(try D5HarnessFixture.temporaryResultFiles(in: displaced), [])
        XCTAssertEqual(try D5HarnessFixture.temporaryResultFiles(in: outputDirectory), [])
    }

    func testAuthorityBoundConcurrentPublishersProduceExactlyOneCompleteResult() async throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }
        let first = fixture.result(status: .stagedFailure, error: "first")
        let second = fixture.result(status: .failure, disposition: .ambiguous, error: "second")

        let successes = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
            for result in [first, second] {
                group.addTask {
                    do {
                        try D5EvidenceResultStore.publish(result, configuration: fixture.configuration)
                        return true
                    } catch {
                        return false
                    }
                }
            }
            var values: [Bool] = []
            for await value in group { values.append(value) }
            return values
        }

        XCTAssertEqual(successes.filter { $0 }.count, 1)
        let published = try D5EvidenceResultStore.load(configuration: fixture.configuration)
        XCTAssertTrue(published == first || published == second)
        XCTAssertEqual(
            try D5HarnessFixture.temporaryResultFiles(in: fixture.outputURL.deletingLastPathComponent()),
            []
        )
    }

    func testAuthorityBoundLoadRejectsExpectedIdentityAndConfigurationEchoMismatches() throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }
        let valid = try fixture.encodedResultObject()
        let replacementRunID = UUID().uuidString
        let mutations: [(String, (inout [String: Any]) -> Void)] = [
            ("runID", { $0["runID"] = replacementRunID }),
            ("scenario", { $0["scenario"] = D5EvidenceConfiguration.Scenario.legacySweep.rawValue }),
            ("role", { $0["role"] = D5EvidenceConfiguration.Role.contender.rawValue }),
            ("runRoot", { object in
                var echo = object["configuration"] as! [String: Any]
                echo["runRoot"] = fixture.runRoot.appendingPathComponent("other").path
                object["configuration"] = echo
            }),
            ("updatesRoot", { object in
                var echo = object["configuration"] as! [String: Any]
                echo["updatesRoot"] = fixture.runRoot.appendingPathComponent("other-updates").path
                object["configuration"] = echo
            }),
            ("output", { object in
                var echo = object["configuration"] as! [String: Any]
                echo["output"] = fixture.outputURL.deletingLastPathComponent().appendingPathComponent("other.json").path
                object["configuration"] = echo
            }),
        ]

        for (name, mutate) in mutations {
            var object = valid
            mutate(&object)
            try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: fixture.outputURL)
            XCTAssertThrowsError(try D5EvidenceResultStore.load(configuration: fixture.configuration), name)
            try FileManager.default.removeItem(at: fixture.outputURL)
        }
    }

    func testAuthorityBoundPublishRejectsForeignConfigurationBeforeCreatingOutputOrTemp() throws {
        let expectedFixture = try D5HarnessFixture.make()
        defer { expectedFixture.remove() }
        let foreignFixture = try D5HarnessFixture.make(scenario: .legacySweep, role: .sweep)
        defer { foreignFixture.remove() }

        XCTAssertThrowsError(try D5EvidenceResultStore.publish(
            foreignFixture.result(),
            configuration: expectedFixture.configuration
        ))
        XCTAssertFalse(FileManager.default.fileExists(atPath: expectedFixture.outputURL.path))
        XCTAssertEqual(
            try D5HarnessFixture.temporaryResultFiles(in: expectedFixture.outputURL.deletingLastPathComponent()),
            []
        )
    }
}

private struct D5InjectedPublicationFailure: Error {}

private struct D5HarnessFixture {
    let allowedRoot: URL
    let runRoot: URL
    let outputURL: URL
    let startGateURL: URL
    let continueGateURL: URL
    let configuration: D5EvidenceConfiguration

    static func make(
        scenario: D5EvidenceConfiguration.Scenario = .dualInstance,
        role: D5EvidenceConfiguration.Role = .owner
    ) throws -> Self {
        let allowedRoot = physicalTemporaryDirectory
            .appendingPathComponent("nusto-d5-result-\(UUID().uuidString)", isDirectory: true)
        let runID = UUID()
        let runRoot = allowedRoot.appendingPathComponent("runs", isDirectory: true)
            .appendingPathComponent(runID.uuidString, isDirectory: true)
        let outputDirectory = runRoot.appendingPathComponent("Output", isDirectory: true)
        let gatesDirectory = runRoot.appendingPathComponent("Gates", isDirectory: true)
        try createRunDirectories(at: runRoot)
        try Data(runID.uuidString.utf8).write(to: runRoot.appendingPathComponent(".nusto-d5-evidence-root"))
        let outputURL = outputDirectory.appendingPathComponent("result.json")
        let startGateURL = gatesDirectory.appendingPathComponent("start.gate")
        let continueGateURL = gatesDirectory.appendingPathComponent("continue.gate")
        let environment = [
            "NUSTO_D5_EVIDENCE_MODE": "1",
            "NUSTO_D5_EVIDENCE_RUN_ID": runID.uuidString,
            "NUSTO_D5_EVIDENCE_ROOT": runRoot.path,
            "NUSTO_D5_EVIDENCE_SCENARIO": scenario.rawValue,
            "NUSTO_D5_EVIDENCE_ROLE": role.rawValue,
            "NUSTO_D5_EVIDENCE_OUTPUT": outputURL.path,
            "NUSTO_D5_EVIDENCE_START_GATE": startGateURL.path,
            "NUSTO_D5_EVIDENCE_CONTINUE_GATE": continueGateURL.path,
        ]
        let configuration = try XCTUnwrap(D5EvidenceConfiguration.resolve(
            environment: environment,
            bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
            allowedRoot: allowedRoot
        ))
        return Self(
            allowedRoot: allowedRoot,
            runRoot: runRoot,
            outputURL: outputURL,
            startGateURL: startGateURL,
            continueGateURL: continueGateURL,
            configuration: configuration
        )
    }

    func result(
        status: D5EvidenceResult.Status = .stagedFailure,
        transactionID: UUID? = nil,
        disposition: D5EvidenceResult.Disposition? = nil,
        sentinels: [String: String] = [:],
        residuals: D5EvidenceResult.ResidualInventory = .init([:]),
        error: String? = "scenario role staged: dualInstance/owner"
    ) -> D5EvidenceResult {
        D5EvidenceResult(
            configuration: configuration,
            app: .init(
                bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
                executablePath: runRoot.appendingPathComponent("Nusto.app/Contents/MacOS/Nusto").path,
                processIdentity: UpdateProcessIdentity(pid: 991, startSeconds: 123, startMicroseconds: 456)
            ),
            status: status,
            transactionID: transactionID,
            disposition: disposition,
            sentinelSHA256: sentinels,
            residuals: residuals,
            isolation: .isolatedDefaults,
            error: error
        )
    }

    func encodedResultObject() throws -> [String: Any] {
        let temporary = outputURL.deletingLastPathComponent().appendingPathComponent("valid.json")
        try D5EvidenceResultStore.publish(result(), to: temporary)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: temporary)) as? [String: Any])
    }

    func remove() { try? FileManager.default.removeItem(at: allowedRoot) }

    static func createRunDirectories(at runRoot: URL) throws {
        try FileManager.default.createDirectory(
            at: runRoot.appendingPathComponent("Output", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: runRoot.appendingPathComponent("Gates", isDirectory: true),
            withIntermediateDirectories: true
        )
        for name in ["Updates", "Workspace", "Settings"] {
            try FileManager.default.createDirectory(at: runRoot.appendingPathComponent(name), withIntermediateDirectories: false)
        }
    }

    static func temporaryResultFiles(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix(".d5-result-") && $0.hasSuffix(".tmp") }
    }

    private static var physicalTemporaryDirectory: URL {
        let path = FileManager.default.temporaryDirectory.path
        return URL(fileURLWithPath: path.hasPrefix("/var/") ? "/private" + path : path, isDirectory: true)
    }
}
#endif
