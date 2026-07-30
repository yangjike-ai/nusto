// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.

#if D5_EVIDENCE_HARNESS
import Darwin
import Foundation
import XCTest

final class D5EvidenceConfigurationTests: XCTestCase {
    func testClosedScenarioAndRoleEnumsContainOnlyD5Values() {
        XCTAssertEqual(
            Set(D5EvidenceConfiguration.Scenario.allCases.map(\.rawValue)),
            ["dualInstance", "interruptedDownload", "interruptedStaging", "legacySweep", "successfulInstall"]
        )
        XCTAssertEqual(D5EvidenceConfiguration.Role(rawValue: "owner"), .owner)
        XCTAssertNil(D5EvidenceConfiguration.Role(rawValue: "other"))
    }

    func testResolvesCompleteCanonicalTuple() throws {
        let fixture = try Fixture.make()
        defer { fixture.remove() }

        let configuration = try XCTUnwrap(
            D5EvidenceConfiguration.resolve(
                environment: fixture.environment(),
                bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
                allowedRoot: fixture.allowedRoot
            )
        )

        let _: UUID = configuration.runID
        XCTAssertEqual(configuration.runID.uuidString, fixture.runID)
        XCTAssertEqual(configuration.runRoot, fixture.runRoot)
        XCTAssertEqual(configuration.updatesRoot, fixture.runRoot.appendingPathComponent("Updates", isDirectory: true))
        XCTAssertEqual(configuration.workspaceRoot, fixture.runRoot.appendingPathComponent("Workspace", isDirectory: true))
        XCTAssertEqual(configuration.settingsRoot, fixture.runRoot.appendingPathComponent("Settings", isDirectory: true))
        XCTAssertEqual(configuration.managedRoots, [configuration.updatesRoot, configuration.workspaceRoot, configuration.settingsRoot])
        XCTAssertEqual(configuration.outputURL, fixture.outputURL)
        XCTAssertEqual(configuration.startGateURL, fixture.startGateURL)
        XCTAssertEqual(configuration.continueGateURL, fixture.continueGateURL)
    }

    func testReturnsNilOnlyWhenModeIsAbsent() throws {
        let fixture = try Fixture.make()
        defer { fixture.remove() }
        XCTAssertNil(try D5EvidenceConfiguration.resolve(
            environment: [:],
            bundleIdentifier: "com.nusto.app",
            allowedRoot: fixture.allowedRoot
        ))
    }

    func testRejectsPartialOrEvidenceBundleActivation() throws {
        let fixture = try Fixture.make()
        defer { fixture.remove() }
        assertRejected([:], fixture: fixture)
        var missingMode = fixture.environment()
        missingMode.removeValue(forKey: "NUSTO_D5_EVIDENCE_MODE")
        assertRejected(missingMode, fixture: fixture)
        assertRejected(["NUSTO_D5_EVIDENCE_OUTPUT": fixture.outputURL.path], fixture: fixture, bundleIdentifier: "com.nusto.app")
    }

    func testRejectsNilBundleIdentifier() throws {
        let fixture = try Fixture.make()
        defer { fixture.remove() }
        assertRejected(fixture.environment(), fixture: fixture, bundleIdentifier: nil)
    }

    func testRejectsMissingOrMalformedActivationFields() throws {
        let fixture = try Fixture.make()
        defer { fixture.remove() }

        for key in ["NUSTO_D5_EVIDENCE_RUN_ID", "NUSTO_D5_EVIDENCE_ROOT", "NUSTO_D5_EVIDENCE_SCENARIO", "NUSTO_D5_EVIDENCE_ROLE", "NUSTO_D5_EVIDENCE_OUTPUT"] {
            var environment = fixture.environment()
            environment.removeValue(forKey: key)
            assertRejected(environment, fixture: fixture)
        }

        for mutation: (inout [String: String]) -> Void in [
            { $0["NUSTO_D5_EVIDENCE_MODE"] = "true" },
            { $0["NUSTO_D5_EVIDENCE_RUN_ID"] = fixture.runID.lowercased() },
            { $0["NUSTO_D5_EVIDENCE_RUN_ID"] = "not-a-uuid" },
            { $0["NUSTO_D5_EVIDENCE_ROOT"] = fixture.runRoot.appendingPathComponent(".").path },
            { $0["NUSTO_D5_EVIDENCE_SCENARIO"] = "unknown" },
            { $0["NUSTO_D5_EVIDENCE_ROLE"] = "unknown" },
            { $0["NUSTO_D5_EVIDENCE_OUTPUT"] = "" },
        ] {
            var environment = fixture.environment()
            mutation(&environment)
            assertRejected(environment, fixture: fixture)
        }
    }

    func testRejectsAuthorityAndPathEscapes() throws {
        let fixture = try Fixture.make()
        defer { fixture.remove() }

        assertRejected(fixture.environment(), fixture: fixture, bundleIdentifier: "com.nusto.app")
        for key in ["NUSTO_D5_EVIDENCE_OUTPUT", "NUSTO_D5_EVIDENCE_START_GATE", "NUSTO_D5_EVIDENCE_CONTINUE_GATE"] {
            var environment = fixture.environment()
            environment[key] = fixture.allowedRoot.appendingPathComponent("outside.json").path
            assertRejected(environment, fixture: fixture)
            environment = fixture.environment()
            environment[key] = fixture.runRoot.appendingPathComponent("../outside.json").path
            assertRejected(environment, fixture: fixture)
        }
    }

    func testRejectsMarkerChainAndOwnerViolations() throws {
        let fixture = try Fixture.make()
        defer { fixture.remove() }

        try "different".data(using: .utf8)!.write(to: fixture.markerURL)
        assertRejected(fixture.environment(), fixture: fixture)
        try fixture.rewriteMarker()
        assertRejected(fixture.environment(), fixture: fixture, currentUID: fixture.currentUID &+ 1)
        try FileManager.default.removeItem(at: fixture.markerURL)
        try FileManager.default.createSymbolicLink(at: fixture.markerURL, withDestinationURL: fixture.outputURL)
        assertRejected(fixture.environment(), fixture: fixture)
    }

    func testRejectsSymlinkedIntermediateAndUnsafeEndpoints() throws {
        let fixture = try Fixture.make()
        defer { fixture.remove() }

        let runs = fixture.allowedRoot.appendingPathComponent("runs", isDirectory: true)
        let displacedRuns = fixture.allowedRoot.appendingPathComponent("runs-real", isDirectory: true)
        try FileManager.default.moveItem(at: runs, to: displacedRuns)
        try FileManager.default.createSymbolicLink(at: runs, withDestinationURL: displacedRuns)
        assertRejected(fixture.environment(), fixture: fixture)

        try FileManager.default.removeItem(at: runs)
        try FileManager.default.moveItem(at: displacedRuns, to: runs)
        try FileManager.default.createSymbolicLink(at: fixture.outputURL, withDestinationURL: fixture.markerURL)
        assertRejected(fixture.environment(), fixture: fixture)
    }

    func testRejectsSymlinkedAllowedRoot() throws {
        let fixture = try Fixture.make()
        let realRoot = fixture.allowedRoot.deletingLastPathComponent()
            .appendingPathComponent(fixture.allowedRoot.lastPathComponent + "-real", isDirectory: true)
        defer {
            fixture.remove()
            try? FileManager.default.removeItem(at: realRoot)
        }
        try FileManager.default.moveItem(at: fixture.allowedRoot, to: realRoot)
        try FileManager.default.createSymbolicLink(at: fixture.allowedRoot, withDestinationURL: realRoot)
        assertRejected(fixture.environment(), fixture: fixture)
    }

    func testRejectsSymlinkedAncestorAboveAllowedRoot() throws {
        let container = Fixture.physicalTemporaryDirectory
            .appendingPathComponent("nusto-d5-evidence-ancestor-\(UUID().uuidString)", isDirectory: true)
        let realParent = container.appendingPathComponent("real", isDirectory: true)
        let linkedParent = container.appendingPathComponent("linked", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: container) }
        try FileManager.default.createDirectory(at: realParent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkedParent, withDestinationURL: realParent)
        let fixture = try Fixture.make(allowedRoot: linkedParent.appendingPathComponent("allowed", isDirectory: true))
        assertRejected(fixture.environment(), fixture: fixture)
    }

    func testRejectsExistingNonRegularOutputAndGate() throws {
        let fixture = try Fixture.make()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.outputURL, withIntermediateDirectories: false)
        assertRejected(fixture.environment(), fixture: fixture)

        let gateFixture = try Fixture.make()
        defer { gateFixture.remove() }
        try FileManager.default.createDirectory(at: gateFixture.startGateURL, withIntermediateDirectories: false)
        assertRejected(gateFixture.environment(), fixture: gateFixture)
    }

    func testRejectsFifoMarkerOutputAndGatesPromptly() throws {
        for endpoint in [
            { (fixture: Fixture) in fixture.markerURL },
            { (fixture: Fixture) in fixture.outputURL },
            { (fixture: Fixture) in fixture.startGateURL },
            { (fixture: Fixture) in fixture.continueGateURL },
        ] {
            let fixture = try Fixture.make()
            defer { fixture.remove() }
            let fifo = endpoint(fixture)
            if fifo == fixture.markerURL {
                try FileManager.default.removeItem(at: fifo)
            }
            try makeFIFO(at: fifo)
            assertRejectsFIFOPromptly(fixture: fixture, fifo: fifo)
        }
    }

    func testRejectsEndpointAliasesAndNames() throws {
        let fixture = try Fixture.make()
        defer { fixture.remove() }
        var environment = fixture.environment()
        environment["NUSTO_D5_EVIDENCE_OUTPUT"] = fixture.markerURL.path
        assertRejected(environment, fixture: fixture)
        environment = fixture.environment()
        environment["NUSTO_D5_EVIDENCE_START_GATE"] = fixture.outputURL.path
        assertRejected(environment, fixture: fixture)
        environment = fixture.environment()
        environment["NUSTO_D5_EVIDENCE_OUTPUT"] = fixture.runRoot.appendingPathComponent("Output/Upper.json").path
        assertRejected(environment, fixture: fixture)
        environment = fixture.environment()
        environment["NUSTO_D5_EVIDENCE_CONTINUE_GATE"] = fixture.runRoot.appendingPathComponent("Gates/é.gate").path
        assertRejected(environment, fixture: fixture)
    }

    func testRejectsEndpointHardLinksAndAuthorityReplacement() throws {
        let fixture = try Fixture.make()
        defer { fixture.remove() }
        XCTAssertEqual(link(fixture.markerURL.path, fixture.outputURL.path), 0)
        assertRejected(fixture.environment(), fixture: fixture)

        let authorityFixture = try Fixture.make()
        defer { authorityFixture.remove() }
        let configuration = try XCTUnwrap(D5EvidenceConfiguration.resolve(environment: authorityFixture.environment(), bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier, allowedRoot: authorityFixture.allowedRoot))
        let displaced = authorityFixture.allowedRoot.appendingPathComponent("displaced", isDirectory: true)
        try FileManager.default.moveItem(at: authorityFixture.runRoot, to: displaced)
        try authorityFixture.createRunRoot()
        XCTAssertThrowsError(try configuration.requireCurrentAuthority())
    }

    func testAuthorityRejectsMutatedOrReplacedMarker() throws {
        let mutated = try Fixture.make()
        defer { mutated.remove() }
        let mutatedConfiguration = try XCTUnwrap(D5EvidenceConfiguration.resolve(environment: mutated.environment(), bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier, allowedRoot: mutated.allowedRoot))
        try "different".data(using: .utf8)!.write(to: mutated.markerURL)
        XCTAssertThrowsError(try mutatedConfiguration.requireCurrentAuthority())

        let replaced = try Fixture.make()
        defer { replaced.remove() }
        let replacedConfiguration = try XCTUnwrap(D5EvidenceConfiguration.resolve(environment: replaced.environment(), bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier, allowedRoot: replaced.allowedRoot))
        try FileManager.default.removeItem(at: replaced.markerURL)
        try replaced.rewriteMarker()
        XCTAssertThrowsError(try replacedConfiguration.requireCurrentAuthority())
    }

    func testConcurrentAuthorityRevalidationSucceeds() throws {
        let fixture = try Fixture.make()
        defer { fixture.remove() }
        let configuration = try XCTUnwrap(D5EvidenceConfiguration.resolve(environment: fixture.environment(), bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier, allowedRoot: fixture.allowedRoot))
        let failures = ResolutionResult()
        DispatchQueue.concurrentPerform(iterations: 200) { _ in
            do { try configuration.requireCurrentAuthority() } catch { failures.store(success: false) }
        }
        XCTAssertTrue(failures.success)
    }

    private func assertRejected(
        _ environment: [String: String],
        fixture: Fixture,
        bundleIdentifier: String? = D5EvidenceConfiguration.requiredBundleIdentifier,
        currentUID: uid_t? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(
            try D5EvidenceConfiguration.resolve(
                environment: environment,
                bundleIdentifier: bundleIdentifier,
                allowedRoot: fixture.allowedRoot,
                currentUID: currentUID ?? fixture.currentUID
            ),
            file: file,
            line: line
        )
    }

    private func assertRejectsFIFOPromptly(fixture: Fixture, fifo: URL) {
        let completed = expectation(description: "FIFO resolution completed")
        let result = ResolutionResult()
        let workerReady = DispatchSemaphore(value: 0)
        let workerGate = DispatchSemaphore(value: 0)
        let worker = DispatchQueue(label: "nusto.d5.fifo.worker")
        worker.async {
            workerReady.signal()
            workerGate.wait()
            do {
                _ = try D5EvidenceConfiguration.resolve(
                    environment: fixture.environment(),
                    bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
                    allowedRoot: fixture.allowedRoot
                )
                result.store(success: true)
            } catch {
                result.store(success: false)
            }
            completed.fulfill()
        }

        XCTAssertEqual(workerReady.wait(timeout: .now() + 1), .success)
        let clock = ContinuousClock()
        let began = clock.now
        workerGate.signal()
        let promptResult = XCTWaiter().wait(for: [completed], timeout: 0.5)
        if promptResult != .completed {
            let rescueFinished = expectation(description: "FIFO rescue writer finished")
            DispatchQueue(label: "nusto.d5.fifo.rescue").async {
                for _ in 0..<1_000 {
                    let descriptor = fifo.path.withCString { open($0, O_WRONLY | O_NONBLOCK) }
                    if descriptor >= 0 {
                        close(descriptor)
                        break
                    }
                    usleep(1_000)
                }
                rescueFinished.fulfill()
            }
            XCTAssertEqual(XCTWaiter().wait(for: [completed], timeout: 2), .completed)
            XCTAssertEqual(XCTWaiter().wait(for: [rescueFinished], timeout: 2), .completed)
            XCTFail("FIFO leaf blocked beyond the prompt deadline")
            return
        }
        XCTAssertFalse(result.success)
        XCTAssertLessThan(clock.now - began, .milliseconds(500), "FIFO leaf must be classified without blocking")
    }

    private func makeFIFO(at url: URL) throws {
        let result = url.path.withCString { mkfifo($0, mode_t(S_IRUSR | S_IWUSR)) }
        XCTAssertEqual(result, 0)
    }
}

private final class ResolutionResult: @unchecked Sendable {
    private let lock = NSLock()
    private var storedSuccess = true

    var success: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedSuccess
    }

    func store(success: Bool) {
        lock.lock()
        storedSuccess = success
        lock.unlock()
    }
}

private struct Fixture {
    let allowedRoot: URL
    let runID: String
    let runRoot: URL
    let markerURL: URL
    let outputURL: URL
    let startGateURL: URL
    let continueGateURL: URL
    let currentUID: uid_t

    static func make(allowedRoot: URL? = nil) throws -> Self {
        let allowedRoot = allowedRoot ?? physicalTemporaryDirectory
            .appendingPathComponent("nusto-d5-evidence-\(UUID().uuidString)", isDirectory: true)
        let runID = "A2D67B39-63E8-4CA7-A62E-3B37D7E9B55A"
        let runRoot = allowedRoot.appendingPathComponent("runs", isDirectory: true)
            .appendingPathComponent(runID, isDirectory: true)
        let outputDirectory = runRoot.appendingPathComponent("Output", isDirectory: true)
        let gatesDirectory = runRoot.appendingPathComponent("Gates", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gatesDirectory, withIntermediateDirectories: true)
        for name in ["Updates", "Workspace", "Settings"] {
            try FileManager.default.createDirectory(at: runRoot.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: false)
        }
        let markerURL = runRoot.appendingPathComponent(".nusto-d5-evidence-root")
        try runID.data(using: .utf8)!.write(to: markerURL)
        return Self(
            allowedRoot: allowedRoot, runID: runID, runRoot: runRoot, markerURL: markerURL,
            outputURL: outputDirectory.appendingPathComponent("evidence.json"),
            startGateURL: gatesDirectory.appendingPathComponent("start.gate"),
            continueGateURL: gatesDirectory.appendingPathComponent("continue.gate"),
            currentUID: getuid()
        )
    }

    func environment() -> [String: String] {
        [
            "NUSTO_D5_EVIDENCE_MODE": "1", "NUSTO_D5_EVIDENCE_RUN_ID": runID,
            "NUSTO_D5_EVIDENCE_ROOT": runRoot.path, "NUSTO_D5_EVIDENCE_SCENARIO": "dualInstance",
            "NUSTO_D5_EVIDENCE_ROLE": "owner", "NUSTO_D5_EVIDENCE_OUTPUT": outputURL.path,
            "NUSTO_D5_EVIDENCE_START_GATE": startGateURL.path,
            "NUSTO_D5_EVIDENCE_CONTINUE_GATE": continueGateURL.path,
        ]
    }

    func rewriteMarker() throws { try runID.data(using: .utf8)!.write(to: markerURL) }
    func remove() { try? FileManager.default.removeItem(at: allowedRoot) }

    func createRunRoot() throws {
        try FileManager.default.createDirectory(at: runRoot.appendingPathComponent("Output", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: runRoot.appendingPathComponent("Gates", isDirectory: true), withIntermediateDirectories: true)
        for name in ["Updates", "Workspace", "Settings"] { try FileManager.default.createDirectory(at: runRoot.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: false) }
        try runID.data(using: .utf8)!.write(to: markerURL)
    }

    static var physicalTemporaryDirectory: URL {
        let path = FileManager.default.temporaryDirectory.path
        let physicalPath = path.hasPrefix("/var/") ? "/private" + path : path
        return URL(fileURLWithPath: physicalPath, isDirectory: true)
    }
}
#endif
