// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.

#if D5_EVIDENCE_HARNESS
import Darwin
import CryptoKit
import Foundation
import XCTest
@testable import Nusto

final class D5EvidenceHarnessTests: XCTestCase {
    func testLegacySweepUsesProductionStrictMatrixRunsOnceAndPreservesEveryAmbiguousControl() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .legacySweep, role: .sweep)
        defer { fixture.remove() }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let matrix = try D5LegacyMatrix.seed(in: fixture.configuration.updatesRoot, now: now)

        let outcome = await D5EvidenceHarness.runOutcome(
            configuration: fixture.configuration,
            appOverride: try fixture.actualAppIdentity(),
            now: now
        )

        XCTAssertEqual(outcome.publication, .callerPublishes)
        let result = outcome.result
        XCTAssertEqual(result.status, .success)
        XCTAssertEqual(result.disposition, .swept)
        XCTAssertEqual(result.acceptedNames, matrix.acceptedNames)
        XCTAssertEqual(result.preservedNames, matrix.preservedNames)
        XCTAssertEqual(result.finalizedObjects, matrix.acceptedNames.count)
        XCTAssertEqual(result.ambiguousDeletionCount, 0)
        XCTAssertEqual(result.sentinelSHA256, matrix.preservedDigests)
        let markerIdentity = try XCTUnwrap(result.legacyMarkerIdentity)
        XCTAssertNotEqual(markerIdentity.device, 0)
        XCTAssertNotEqual(markerIdentity.inode, 0)

        for name in matrix.acceptedNames {
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: fixture.configuration.updatesRoot.appendingPathComponent(name).path
            ), name)
        }
        for name in matrix.preservedNames {
            XCTAssertTrue(D5LegacyMatrix.entryExists(
                name,
                below: fixture.configuration.updatesRoot
            ), name)
        }
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: fixture.configuration.updatesRoot
                .appendingPathComponent(".legacy-update-sweep.json").path
        ))
    }

    func testLegacyResultSchemaRoundTripsClosedFieldsAndEncodesNilExplicitly() throws {
        let fixture = try D5HarnessFixture.make(scenario: .legacySweep, role: .sweep)
        defer { fixture.remove() }
        let result = fixture.result(
            status: .success,
            finalizedObjects: 3,
            disposition: .swept,
            acceptedNames: [
                "Downloads/A9913505-DCD1-47CE-A70A-D6A92D96E913",
                "Staging/2.3.4",
                "Staging/install-2.3.4.zsh",
            ],
            preservedNames: ["Downloads/nested", "Staging/٢.٣.٤"],
            legacyMarkerIdentity: .init(device: 12, inode: 34),
            ambiguousDeletionCount: 0,
            sentinels: [
                "Downloads/nested": String(repeating: "a", count: 64),
                "Staging/٢.٣.٤": String(repeating: "b", count: 64),
            ],
            error: nil
        )

        try D5EvidenceResultStore.publish(result, to: fixture.outputURL)
        XCTAssertEqual(try D5EvidenceResultStore.load(fixture.outputURL), result)

        let nilURL = fixture.outputURL.deletingLastPathComponent().appendingPathComponent("legacy-nil.json")
        try D5EvidenceResultStore.publish(fixture.result(), to: nilURL)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: nilURL)) as? [String: Any]
        )
        for key in ["acceptedNames", "preservedNames", "legacyMarkerIdentity", "ambiguousDeletionCount"] {
            XCTAssertTrue(object[key] is NSNull, key)
        }
    }

    func testEvidenceResultSchemaAlwaysEncodesBrokerEvidenceFields() throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }
        try D5EvidenceResultStore.publish(fixture.result(), to: fixture.outputURL)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fixture.outputURL)) as? [String: Any]
        )

        XCTAssertTrue(object.keys.contains("brokerProcessIdentity"))
        XCTAssertTrue(object.keys.contains("brokerExitStatus"))
        XCTAssertTrue(object["brokerProcessIdentity"] is NSNull)
        XCTAssertTrue(object["brokerExitStatus"] is NSNull)
    }

    func testLegacyResultSchemaRejectsUnsafeUnsortedDuplicateNamesInvalidIdentityAndNegativeCount() throws {
        let fixture = try D5HarnessFixture.make(scenario: .legacySweep, role: .sweep)
        defer { fixture.remove() }
        let mutations: [D5EvidenceResult] = [
            fixture.result(acceptedNames: ["Staging/2.0", "Downloads/A9913505-DCD1-47CE-A70A-D6A92D96E913"]),
            fixture.result(preservedNames: ["Staging/2.0", "Staging/2.0"]),
            fixture.result(acceptedNames: ["../outside"]),
            fixture.result(preservedNames: ["/absolute"]),
            fixture.result(acceptedNames: ["Other/2.0"]),
            fixture.result(preservedNames: ["Staging/nested/2.0"]),
            fixture.result(acceptedNames: ["Staging/2.0"], preservedNames: ["Staging/2.0"]),
            fixture.result(legacyMarkerIdentity: .init(device: 0, inode: 1)),
            fixture.result(legacyMarkerIdentity: .init(device: 1, inode: 0)),
            fixture.result(ambiguousDeletionCount: -1),
        ]

        for (index, result) in mutations.enumerated() {
            let output = fixture.outputURL.deletingLastPathComponent()
                .appendingPathComponent("legacy-invalid-\(index).json")
            XCTAssertThrowsError(try D5EvidenceResultStore.publish(result, to: output), "mutation \(index)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        }
    }

    func testLegacyResultSchemaRejectsEveryMissingFieldAndUnknownMarkerField() throws {
        let fixture = try D5HarnessFixture.make(scenario: .legacySweep, role: .sweep)
        defer { fixture.remove() }
        let valid = try fixture.encodedResultObject()
        for (index, key) in [
            "acceptedNames", "preservedNames", "legacyMarkerIdentity", "ambiguousDeletionCount",
        ].enumerated() {
            var object = valid
            object.removeValue(forKey: key)
            let output = fixture.outputURL.deletingLastPathComponent()
                .appendingPathComponent("legacy-missing-\(index).json")
            try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: output)
            XCTAssertThrowsError(try D5EvidenceResultStore.load(output), key)
        }

        var unknown = valid
        unknown["legacyMarkerIdentity"] = ["device": 1, "inode": 2, "surprise": 3]
        let output = fixture.outputURL.deletingLastPathComponent()
            .appendingPathComponent("legacy-marker-unknown.json")
        try JSONSerialization.data(withJSONObject: unknown, options: [.sortedKeys]).write(to: output)
        XCTAssertThrowsError(try D5EvidenceResultStore.load(output))
    }

    func testLegacyResultSchemaRejectsEveryDispositionTupleMismatch() throws {
        let legacy = try D5HarnessFixture.make(scenario: .legacySweep, role: .sweep)
        defer { legacy.remove() }
        let dual = try D5HarnessFixture.make(scenario: .dualInstance, role: .owner)
        defer { dual.remove() }
        let invalid = [
            legacy.result(status: .success, disposition: nil, error: nil),
            legacy.result(status: .success, disposition: .ambiguous, error: nil),
            dual.result(status: .success, disposition: .swept, error: nil),
            legacy.result(status: .failure, disposition: .swept, error: "failed"),
        ]

        for (index, result) in invalid.enumerated() {
            let output = legacy.outputURL.deletingLastPathComponent()
                .appendingPathComponent("legacy-tuple-invalid-\(index).json")
            XCTAssertThrowsError(try D5EvidenceResultStore.publish(result, to: output), "mutation \(index)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        }
    }

    func testLegacyResultSchemaRejectsAcceptedNamesOutsideProductionGrammarAndMissingKinds() throws {
        let fixture = try D5HarnessFixture.make(scenario: .legacySweep, role: .sweep)
        defer { fixture.remove() }
        let invalidAcceptedNames = [
            ["Downloads/not-a-uuid", "Staging/2.3.4", "Staging/install-2.3.4.zsh"],
            ["Downloads/a9913505-dcd1-47ce-a70a-d6a92d96e913", "Staging/2.3.4", "Staging/install-2.3.4.zsh"],
            ["Downloads/A9913505-DCD1-47CE-A70A-D6A92D96E913", "Staging/install-2.3.4.zsh", "Staging/release-latest"],
            ["Downloads/A9913505-DCD1-47CE-A70A-D6A92D96E913", "Staging/2.3.4", "Staging/install-release.zsh"],
            ["Downloads/A9913505-DCD1-47CE-A70A-D6A92D96E913", "Staging/2.3.4"],
            ["Downloads/A9913505-DCD1-47CE-A70A-D6A92D96E913", "Staging/install-2.3.4.zsh"],
            ["Staging/2.3.4", "Staging/install-2.3.4.zsh"],
        ]

        for (index, names) in invalidAcceptedNames.enumerated() {
            let output = fixture.outputURL.deletingLastPathComponent()
                .appendingPathComponent("legacy-accepted-invalid-\(index).json")
            XCTAssertThrowsError(try D5EvidenceResultStore.publish(
                fixture.completedLegacyResult(acceptedNames: names.sorted()),
                to: output
            ), "mutation \(index)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        }
    }

    func testLegacySnapshotRejectsUpdatesPathReplacementAgainstRetainedAuthority() throws {
        let fixture = try D5HarnessFixture.make(scenario: .legacySweep, role: .sweep)
        defer { fixture.remove() }
        let store = try UpdateArtifactStore(root: fixture.configuration.updatesRoot)
        let displaced = fixture.runRoot.appendingPathComponent("Updates-old", isDirectory: true)
        try FileManager.default.moveItem(at: fixture.configuration.updatesRoot, to: displaced)
        try FileManager.default.createDirectory(
            at: fixture.configuration.updatesRoot,
            withIntermediateDirectories: false
        )

        XCTAssertThrowsError(try D5LegacyEvidenceSnapshot.captureWholeTree(
            configuration: fixture.configuration,
            expectedRootIdentity: store.rootIdentity,
            limits: .evidence
        ))
    }

    func testLegacySnapshotFailsClosedAtDepthEntryAndTotalByteBudgets() throws {
        let fixture = try D5HarnessFixture.make(scenario: .legacySweep, role: .sweep)
        defer { fixture.remove() }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try D5LegacyMatrix.seed(in: fixture.configuration.updatesRoot, now: now)
        let store = try UpdateArtifactStore(root: fixture.configuration.updatesRoot)
        let limits = [
            D5LegacySnapshotLimits(maxDepth: 1, maxEntries: 1_000, maxTotalRegularBytes: 1_000_000),
            D5LegacySnapshotLimits(maxDepth: 32, maxEntries: 1, maxTotalRegularBytes: 1_000_000),
            D5LegacySnapshotLimits(maxDepth: 32, maxEntries: 1_000, maxTotalRegularBytes: 1),
        ]

        for (index, limit) in limits.enumerated() {
            XCTAssertThrowsError(try D5LegacyEvidenceSnapshot.captureDirectChildren(
                configuration: fixture.configuration,
                expectedRootIdentity: store.rootIdentity,
                limits: limit
            ), "limit \(index)")
        }
    }

    func testLegacySnapshotTraversalBudgetRejectsRepeatedDirectoryIdentity() throws {
        let identity = UpdateFilesystemIdentity(device: 12, inode: 34)
        var budget = D5LegacySnapshotTraversalBudget(limits: .evidence)
        try budget.registerRoot(identity)

        XCTAssertThrowsError(try budget.registerDirectory(identity, depth: 1))
    }

    func testLegacySnapshotSeparatesStableContentFromRecursiveStructuralIdentity() throws {
        let fixture = try D5HarnessFixture.make(scenario: .legacySweep, role: .sweep)
        defer { fixture.remove() }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try D5LegacyMatrix.seed(in: fixture.configuration.updatesRoot, now: now)
        let store = try UpdateArtifactStore(root: fixture.configuration.updatesRoot)
        let before = try D5LegacyEvidenceSnapshot.captureDirectChildren(
            configuration: fixture.configuration,
            expectedRootIdentity: store.rootIdentity,
            limits: .evidence
        )
        let beforeEntry = try XCTUnwrap(before["Downloads/nested"])
        let nestedRoot = fixture.configuration.updatesRoot
            .appendingPathComponent("Downloads/nested", isDirectory: true)
        let childName = "D9913505-DCD1-47CE-A70A-D6A92D96E913"
        let child = nestedRoot.appendingPathComponent(childName, isDirectory: true)
        var beforeChildMetadata = stat()
        XCTAssertEqual(lstat(child.path, &beforeChildMetadata), 0)

        let displaced = fixture.runRoot.appendingPathComponent("displaced-nested-child", isDirectory: true)
        try FileManager.default.moveItem(at: child, to: displaced)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        try Data("nested".utf8).write(to: child.appendingPathComponent("payload.bin"))
        try FileManager.default.setAttributes(
            [.modificationDate: beforeEntry.modificationDate],
            ofItemAtPath: nestedRoot.path
        )

        var afterChildMetadata = stat()
        XCTAssertEqual(lstat(child.path, &afterChildMetadata), 0)
        XCTAssertNotEqual(beforeChildMetadata.st_ino, afterChildMetadata.st_ino)
        let after = try D5LegacyEvidenceSnapshot.captureDirectChildren(
            configuration: fixture.configuration,
            expectedRootIdentity: store.rootIdentity,
            limits: .evidence
        )
        let afterEntry = try XCTUnwrap(after["Downloads/nested"])

        XCTAssertEqual(beforeEntry.modificationSeconds, afterEntry.modificationSeconds)
        XCTAssertEqual(beforeEntry.modificationNanoseconds, afterEntry.modificationNanoseconds)
        XCTAssertEqual(beforeEntry.contentDigest, afterEntry.contentDigest)
        XCTAssertNotEqual(beforeEntry.structuralDigest, afterEntry.structuralDigest)
        XCTAssertNotEqual(beforeEntry, afterEntry)
    }

    @MainActor
    func testInterruptedDownloadUsesProductionControllerAndExposesExactPartialDownloadingState() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .interruptedDownload, outputName: "owner.json")
        defer { fixture.remove() }
        let ownerProcess = try D5SleepProcess.spawn()
        defer { ownerProcess.killAndReap() }
        let ownerIdentity = try XCTUnwrap(ownerProcess.identity)
        let blocked = expectation(description: "download blocked after partial write")
        var observation: D5InterruptedObservation?
        let downloader = D5BlockingDownloader { value in
            observation = value
            blocked.fulfill()
        }
        let environment = try D5EvidenceControllerEnvironment(
            configuration: fixture.configuration,
            ownerIdentity: ownerIdentity,
            downloader: downloader,
            extractor: D5DeterministicExtractor()
        )
        let controller = UpdateController(environment: environment)
        let task = Task { @MainActor in
            await controller.processHeartbeatUpdate(D5EvidenceControllerEnvironment.updateFixture)
        }

        await fulfillment(of: [blocked], timeout: 2)
        let captured = try XCTUnwrap(observation)
        XCTAssertEqual(captured.phase, .downloading)
        XCTAssertEqual(captured.transactionCount, 1)
        XCTAssertEqual(captured.ownershipRecord.originalRelativeName, captured.transactionID.uuidString)
        XCTAssertEqual(captured.transactionID.uuidString, captured.archiveURL.deletingLastPathComponent().lastPathComponent)
        XCTAssertEqual(captured.partialBytes, D5BlockingDownloader.partialBytes)
        XCTAssertEqual(
            captured.archiveURL.deletingLastPathComponent().deletingLastPathComponent().resolvingSymlinksInPath(),
            fixture.configuration.updatesRoot.resolvingSymlinksInPath()
        )

        task.cancel()
        await task.value
    }

    @MainActor
    func testInterruptedStagingUsesProductionControllerAndInjectedSynchronousPauseAfterPartialApp() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .interruptedStaging, outputName: "owner.json")
        defer { fixture.remove() }
        let ownerProcess = try D5SleepProcess.spawn()
        defer { ownerProcess.killAndReap() }
        let ownerIdentity = try XCTUnwrap(ownerProcess.identity)
        var observation: D5InterruptedObservation?
        let extractor = D5BlockingExtractor(
            onBlocked: { observation = $0 },
            pause: { throw D5InjectedPause() }
        )
        let environment = try D5EvidenceControllerEnvironment(
            configuration: fixture.configuration,
            ownerIdentity: ownerIdentity,
            downloader: D5DeterministicDownloader(),
            extractor: extractor
        )
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(D5EvidenceControllerEnvironment.updateFixture)

        let captured = try XCTUnwrap(observation)
        XCTAssertEqual(captured.phase, .staging)
        XCTAssertEqual(captured.transactionCount, 1)
        XCTAssertEqual(captured.ownershipRecord.originalRelativeName, captured.transactionID.uuidString)
        let partial = try XCTUnwrap(captured.stagedAppURL)
            .appendingPathComponent("Contents/partial.bin")
        XCTAssertEqual(captured.partialBytes, D5BlockingExtractor.partialBytes)
        XCTAssertEqual(
            partial.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().resolvingSymlinksInPath(),
            fixture.configuration.updatesRoot.resolvingSymlinksInPath()
        )
    }

    @MainActor
    func testSuccessfulInstallUsesProductionControllerRealHelperAndLeavesNoManagedResiduals() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let sourceDirectory = fixture.runRoot.appendingPathComponent("Fixture", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: false)
        let sourceAppURL = sourceDirectory.appendingPathComponent("Nusto.app", isDirectory: true)
        try FileManager.default.copyItem(at: Bundle.main.bundleURL, to: sourceAppURL)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: sourceAppURL.appendingPathComponent("Contents/MacOS/Nusto").path
        ), "hosted test bundle must provide the built Nusto app fixture: \(Bundle.main.bundleURL.path)")
        XCTAssertTrue(sourceAppURL.resolvingSymlinksInPath().path.hasPrefix(
            fixture.allowedRoot.resolvingSymlinksInPath().path + "/"
        ))
        XCTAssertTrue(sourceAppURL.isFileURL)
        XCTAssertNoThrow(try D5EvidenceSourceAppBinding(sourceAppURL).requireCurrent())
        let app = D5EvidenceResult.AppIdentity(
            bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
            executablePath: sourceAppURL.appendingPathComponent("Contents/MacOS/Nusto").path,
            processIdentity: try XCTUnwrap(UpdateProcessIdentity.current())
        )

        let result = try await D5EvidenceHarness.runSuccessfulInstall(
            configuration: fixture.configuration,
            app: app,
            sourceAppURL: sourceAppURL,
            timeout: .seconds(60)
        )

        XCTAssertEqual(result.status, .success)
        XCTAssertEqual(result.disposition, .installed)
        XCTAssertEqual(result.observedPhase, .installing)
        XCTAssertEqual(result.transactionCount, 1)
        XCTAssertNotNil(result.transactionID)
        let dummy = try XCTUnwrap(result.targetProcessIdentity)
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: dummy.pid), "the exact dummy process must be reaped")
        let helper = try XCTUnwrap(result.helperProcessIdentity)
        XCTAssertEqual(result.helperExitStatus, 0)
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: helper.pid), "the exact helper process must be reaped")
        let broker = try XCTUnwrap(result.brokerProcessIdentity)
        XCTAssertEqual(result.brokerExitStatus, 0)
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: broker.pid), "the exact broker process must be reaped")
        XCTAssertEqual(Set(result.residuals.all.keys), Set(D5EvidenceResult.ResidualClass.allCases))
        for residualClass in D5EvidenceResult.ResidualClass.allCases {
            XCTAssertEqual(result.residuals[residualClass], .init(count: 0, bytes: 0), residualClass.rawValue)
        }
        XCTAssertTrue(result.isolation.currentAppBelowRunRoot)
        XCTAssertTrue(result.isolation.stagedAppBelowRunRoot)
        XCTAssertTrue(result.isolation.relaunchExecutableInjected)
        XCTAssertTrue(result.isolation.applicationsDirectoryUntouched)
        XCTAssertTrue(result.isolation.userApplicationSupportUntouched)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: fixture.runRoot.appendingPathComponent("Current/Nusto.app/Contents/MacOS/Nusto").path
        ))
    }

    func testSuccessfulInstallSourceBindingRejectsAppAndIntermediateSymlinks() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-d5-source-binding-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Nusto.app", isDirectory: true)
        let executable = app.appendingPathComponent("Contents/MacOS/Nusto")
        try FileManager.default.createDirectory(
            at: executable.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("binary".utf8).write(to: executable)
        let appLink = root.appendingPathComponent("Linked.app")
        try FileManager.default.createSymbolicLink(at: appLink, withDestinationURL: app)
        XCTAssertThrowsError(try D5EvidenceSourceAppBinding(appLink))

        let binding = try D5EvidenceSourceAppBinding(app)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let displaced = root.appendingPathComponent("displaced-contents", isDirectory: true)
        try FileManager.default.moveItem(at: contents, to: displaced)
        try FileManager.default.createSymbolicLink(at: contents, withDestinationURL: displaced)
        XCTAssertThrowsError(try binding.requireCurrent())
        XCTAssertThrowsError(try D5EvidenceSourceAppBinding(app))
    }

    func testDescriptorCopyUsesBoundSourceAfterPathSwapAndPreservesExternalSentinel() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-d5-descriptor-copy-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Nusto.app", isDirectory: true)
        let executable = source.appendingPathComponent("Contents/MacOS/Nusto")
        try FileManager.default.createDirectory(
            at: executable.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("bound-binary".utf8).write(to: executable)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o773],
            ofItemAtPath: executable.deletingLastPathComponent().path
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o751],
            ofItemAtPath: executable.path
        )
        try FileManager.default.createSymbolicLink(
            atPath: source.appendingPathComponent("Contents/Current").path,
            withDestinationPath: "MacOS"
        )
        let binding = try D5EvidenceSourceAppBinding(source)
        let displaced = root.appendingPathComponent("bound-source", isDirectory: true)
        let external = root.appendingPathComponent("external", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let sentinel = external.appendingPathComponent("sentinel.bin")
        try Data("external-sentinel".utf8).write(to: sentinel)
        try FileManager.default.moveItem(at: source, to: displaced)
        try FileManager.default.createSymbolicLink(at: source, withDestinationURL: external)
        let destinationDescriptor = destination.path.withCString {
            open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        XCTAssertGreaterThanOrEqual(destinationDescriptor, 0)
        defer { close(destinationDescriptor) }

        try binding.copyApp(to: destinationDescriptor, name: "Nusto.app")

        XCTAssertEqual(
            try Data(contentsOf: destination.appendingPathComponent("Nusto.app/Contents/MacOS/Nusto")),
            Data("bound-binary".utf8)
        )
        XCTAssertEqual(try Data(contentsOf: sentinel), Data("external-sentinel".utf8))
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(
                atPath: destination.appendingPathComponent("Nusto.app/Contents/Current").path
            ),
            "MacOS"
        )
        let copiedMacOS = try FileManager.default.attributesOfItem(
            atPath: destination.appendingPathComponent("Nusto.app/Contents/MacOS").path
        )
        let copiedExecutable = try FileManager.default.attributesOfItem(
            atPath: destination.appendingPathComponent("Nusto.app/Contents/MacOS/Nusto").path
        )
        XCTAssertEqual((copiedMacOS[.posixPermissions] as? NSNumber)?.intValue, 0o773)
        XCTAssertEqual((copiedExecutable[.posixPermissions] as? NSNumber)?.intValue, 0o751)
    }

    func testProductionDescriptorMoveRejectsLeafSwapBeforeRename() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-d5-production-descriptor-move-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let current = root.appendingPathComponent("Current", isDirectory: true)
        let updates = root.appendingPathComponent("Updates", isDirectory: true)
        let transaction = updates.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let staging = transaction.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let app = current.appendingPathComponent("Nusto.app", isDirectory: true)
        let external = root.appendingPathComponent("external.app", isDirectory: true)
        try D5HarnessFixture.directory(app, file: "payload", byteCount: 3)
        try D5HarnessFixture.directory(external, file: "sentinel", byteCount: 7)
        let originalAppPayload = try Data(contentsOf: app.appendingPathComponent("payload"))
        let originalExternalSentinel = try Data(contentsOf: external.appendingPathComponent("sentinel"))
        let expected = try filesystemIdentity(at: app)
        let descriptors = try D5DescriptorCommandFixture(
            current: current,
            updates: updates,
            transaction: transaction,
            staging: staging
        )
        defer { descriptors.close() }
        var swapped = false
        let command = D5UpdateInstallerDescriptorCommand(
            descriptors: descriptors.values,
            observe: { event in
                guard event == .beforeNamespaceMutation else { return }
                let result = "Nusto.app".withCString { source in
                    external.path.withCString { destination in
                        renameatx_np(
                            descriptors.values.current,
                            source,
                            AT_FDCWD,
                            destination,
                            UInt32(RENAME_SWAP)
                        )
                    }
                }
                XCTAssertEqual(result, 0)
                swapped = true
            }
        )

        XCTAssertEqual(command.run(arguments: [
            "current-to-backup",
            "Nusto.app.backup-test-123-\(UUID().uuidString)",
            "\(expected.device):\(expected.inode)",
        ]), 1)
        XCTAssertTrue(swapped)
        XCTAssertEqual(try Data(contentsOf: app.appendingPathComponent("sentinel")), originalExternalSentinel)
        XCTAssertEqual(try Data(contentsOf: external.appendingPathComponent("payload")), originalAppPayload)
    }

    func testProductionDescriptorRemoveRejectsLeafSwapBeforeUnlink() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-d5-production-descriptor-remove-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let current = root.appendingPathComponent("Current", isDirectory: true)
        let updates = root.appendingPathComponent("Updates", isDirectory: true)
        let transaction = updates.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let staging = transaction.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let archive = transaction.appendingPathComponent("update.zip")
        let external = root.appendingPathComponent("external.bin")
        try Data("bound-archive".utf8).write(to: archive)
        try Data("external-sentinel".utf8).write(to: external)
        let originalArchive = try Data(contentsOf: archive)
        let originalExternal = try Data(contentsOf: external)
        let expected = try filesystemIdentity(at: archive)
        let descriptors = try D5DescriptorCommandFixture(
            current: current,
            updates: updates,
            transaction: transaction,
            staging: staging
        )
        defer { descriptors.close() }
        var swapped = false
        let command = D5UpdateInstallerDescriptorCommand(
            descriptors: descriptors.values,
            observe: { event in
                guard event == .beforeNamespaceMutation else { return }
                let result = "update.zip".withCString { source in
                    external.path.withCString { destination in
                        renameatx_np(
                            descriptors.values.transaction,
                            source,
                            AT_FDCWD,
                            destination,
                            UInt32(RENAME_SWAP)
                        )
                    }
                }
                XCTAssertEqual(result, 0)
                swapped = true
            }
        )

        XCTAssertEqual(command.run(arguments: [
            "remove-archive",
            "\(expected.device):\(expected.inode)",
        ]), 1)
        XCTAssertTrue(swapped)
        XCTAssertEqual(try Data(contentsOf: archive), originalExternal)
        XCTAssertEqual(try Data(contentsOf: external), originalArchive)
    }

    func testProductionDescriptorRemoveAtomicallyCapturesFinalWindowSwapWithoutDeletingWrongObject() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-d5-production-capture-swap-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let current = root.appendingPathComponent("Current", isDirectory: true)
        let updates = root.appendingPathComponent("Updates", isDirectory: true)
        let transaction = updates.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let staging = transaction.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let archive = transaction.appendingPathComponent("update.zip")
        let external = root.appendingPathComponent("external-sentinel.bin")
        let archiveBytes = Data("bound-archive".utf8)
        let externalBytes = Data("external-sentinel".utf8)
        try archiveBytes.write(to: archive)
        try externalBytes.write(to: external)
        let expected = try filesystemIdentity(at: archive)
        let descriptors = try D5DescriptorCommandFixture(
            current: current,
            updates: updates,
            transaction: transaction,
            staging: staging
        )
        defer { descriptors.close() }
        var swapped = false
        let command = D5UpdateInstallerDescriptorCommand(
            descriptors: descriptors.values,
            observe: { event in
                guard event == .beforeAtomicCapture else { return }
                let result = archive.path.withCString { source in
                    external.path.withCString { destination in
                        renameatx_np(
                            AT_FDCWD,
                            source,
                            AT_FDCWD,
                            destination,
                            UInt32(RENAME_SWAP)
                        )
                    }
                }
                XCTAssertEqual(result, 0)
                swapped = true
            }
        )

        XCTAssertEqual(command.run(arguments: [
            "remove-archive",
            "\(expected.device):\(expected.inode)",
        ]), 1)
        XCTAssertTrue(swapped)
        XCTAssertEqual(try Data(contentsOf: external), archiveBytes)
        let quarantineName = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(atPath: transaction.path).first {
                $0.hasPrefix(".nusto-update-quarantine-")
            }
        )
        XCTAssertEqual(
            try Data(contentsOf: transaction.appendingPathComponent(quarantineName)),
            externalBytes
        )
    }

    func testProductionDescriptorRemoveRetainsSameInodeRewriteCapturedAtFinalWindow() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-d5-production-capture-rewrite-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let current = root.appendingPathComponent("Current", isDirectory: true)
        let updates = root.appendingPathComponent("Updates", isDirectory: true)
        let transaction = updates.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let staging = transaction.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let archive = transaction.appendingPathComponent("update.zip")
        try Data("bound-archive".utf8).write(to: archive)
        let expected = try filesystemIdentity(at: archive)
        let descriptors = try D5DescriptorCommandFixture(
            current: current,
            updates: updates,
            transaction: transaction,
            staging: staging
        )
        defer { descriptors.close() }
        var rewritten = false
        let command = D5UpdateInstallerDescriptorCommand(
            descriptors: descriptors.values,
            observe: { event in
                guard event == .beforeAtomicCapture else { return }
                let descriptor = archive.path.withCString {
                    open($0, O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC)
                }
                XCTAssertGreaterThanOrEqual(descriptor, 0)
                defer { close(descriptor) }
                var byte = UInt8(ascii: "!")
                XCTAssertEqual(write(descriptor, &byte, 1), 1)
                XCTAssertEqual(fsync(descriptor), 0)
                rewritten = true
            }
        )

        XCTAssertEqual(command.run(arguments: [
            "remove-archive",
            "\(expected.device):\(expected.inode)",
        ]), 1)
        XCTAssertTrue(rewritten)
        let quarantineName = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(atPath: transaction.path).first {
                $0.hasPrefix(".nusto-update-quarantine-")
            }
        )
        XCTAssertEqual(
            try Data(contentsOf: transaction.appendingPathComponent(quarantineName)),
            Data("bound-archive!".utf8)
        )
    }

    func testProductionDescriptorRemoveTreeRejectsNestedRegularSwapBeforeUnlink() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-d5-production-descriptor-tree-regular-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let current = root.appendingPathComponent("Current", isDirectory: true)
        let updates = root.appendingPathComponent("Updates", isDirectory: true)
        let transaction = updates.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let staging = transaction.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let backupName = "Nusto.app.backup-test-123-\(UUID().uuidString)"
        let backup = current.appendingPathComponent(backupName, isDirectory: true)
        let nestedPayload = backup.appendingPathComponent("Contents/payload.bin")
        let external = root.appendingPathComponent("external-sentinel.bin")
        try FileManager.default.createDirectory(
            at: nestedPayload.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("bound-payload".utf8).write(to: nestedPayload)
        try Data("external-sentinel".utf8).write(to: external)
        let originalPayload = try Data(contentsOf: nestedPayload)
        let originalExternal = try Data(contentsOf: external)
        let expected = try filesystemIdentity(at: backup)
        let descriptors = try D5DescriptorCommandFixture(
            current: current,
            updates: updates,
            transaction: transaction,
            staging: staging
        )
        defer { descriptors.close() }
        var observationCount = 0
        var swapped = false
        let command = D5UpdateInstallerDescriptorCommand(
            descriptors: descriptors.values,
            observe: { event in
                guard event == .beforeNamespaceMutation else { return }
                observationCount += 1
                guard observationCount == 2 else { return }
                let quarantine = try XCTUnwrap(
                    FileManager.default.contentsOfDirectory(atPath: current.path).first {
                        $0.hasPrefix(".nusto-update-quarantine-")
                    }
                )
                let capturedPayload = current.appendingPathComponent(quarantine)
                    .appendingPathComponent("Contents/payload.bin")
                let result = capturedPayload.path.withCString { source in
                    external.path.withCString { destination in
                        renameatx_np(
                            AT_FDCWD,
                            source,
                            AT_FDCWD,
                            destination,
                            UInt32(RENAME_SWAP)
                        )
                    }
                }
                XCTAssertEqual(result, 0)
                swapped = true
            }
        )

        XCTAssertEqual(command.run(arguments: [
            "remove-backup",
            backupName,
            "\(expected.device):\(expected.inode)",
        ]), 1)
        XCTAssertTrue(swapped)
        let quarantine = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(atPath: current.path).first {
                $0.hasPrefix(".nusto-update-quarantine-")
            }
        )
        let capturedPayload = current.appendingPathComponent(quarantine)
            .appendingPathComponent("Contents/payload.bin")
        XCTAssertEqual(try Data(contentsOf: capturedPayload), originalExternal)
        XCTAssertEqual(try Data(contentsOf: external), originalPayload)
    }

    func testProductionDescriptorRemoveTreeRejectsNestedSymlinkSwapBeforeUnlink() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-d5-production-descriptor-tree-symlink-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let current = root.appendingPathComponent("Current", isDirectory: true)
        let updates = root.appendingPathComponent("Updates", isDirectory: true)
        let transaction = updates.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let staging = transaction.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let backupName = "Nusto.app.backup-test-123-\(UUID().uuidString)"
        let backup = current.appendingPathComponent(backupName, isDirectory: true)
        let nestedLink = backup.appendingPathComponent("Contents/current")
        let externalLink = root.appendingPathComponent("external-sentinel-link")
        try FileManager.default.createDirectory(
            at: nestedLink.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            atPath: nestedLink.path,
            withDestinationPath: "bound-target"
        )
        try FileManager.default.createSymbolicLink(
            atPath: externalLink.path,
            withDestinationPath: "external-sentinel-target"
        )
        let expected = try filesystemIdentity(at: backup)
        let descriptors = try D5DescriptorCommandFixture(
            current: current,
            updates: updates,
            transaction: transaction,
            staging: staging
        )
        defer { descriptors.close() }
        var observationCount = 0
        var swapped = false
        let command = D5UpdateInstallerDescriptorCommand(
            descriptors: descriptors.values,
            observe: { event in
                guard event == .beforeNamespaceMutation else { return }
                observationCount += 1
                guard observationCount == 2 else { return }
                let quarantine = try XCTUnwrap(
                    FileManager.default.contentsOfDirectory(atPath: current.path).first {
                        $0.hasPrefix(".nusto-update-quarantine-")
                    }
                )
                let capturedLink = current.appendingPathComponent(quarantine)
                    .appendingPathComponent("Contents/current")
                let result = capturedLink.path.withCString { source in
                    externalLink.path.withCString { destination in
                        renameatx_np(
                            AT_FDCWD,
                            source,
                            AT_FDCWD,
                            destination,
                            UInt32(RENAME_SWAP)
                        )
                    }
                }
                XCTAssertEqual(result, 0)
                swapped = true
            }
        )

        XCTAssertEqual(command.run(arguments: [
            "remove-backup",
            backupName,
            "\(expected.device):\(expected.inode)",
        ]), 1)
        XCTAssertTrue(swapped)
        let quarantine = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(atPath: current.path).first {
                $0.hasPrefix(".nusto-update-quarantine-")
            }
        )
        let capturedLink = current.appendingPathComponent(quarantine)
            .appendingPathComponent("Contents/current")
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: capturedLink.path),
            "external-sentinel-target"
        )
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: externalLink.path),
            "bound-target"
        )
    }

    func testProductionDescriptorRemoveTreeRejectsNestedEmptyDirectorySwapBeforeRmdir() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-d5-production-descriptor-tree-directory-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let current = root.appendingPathComponent("Current", isDirectory: true)
        let updates = root.appendingPathComponent("Updates", isDirectory: true)
        let transaction = updates.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let staging = transaction.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let backupName = "Nusto.app.backup-test-123-\(UUID().uuidString)"
        let backup = current.appendingPathComponent(backupName, isDirectory: true)
        let nestedDirectory = backup.appendingPathComponent("Contents/Empty", isDirectory: true)
        let externalDirectory = root.appendingPathComponent("external-sentinel", isDirectory: true)
        try FileManager.default.createDirectory(
            at: nestedDirectory,
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: externalDirectory,
            withIntermediateDirectories: false
        )
        let nestedIdentity = try filesystemIdentity(at: nestedDirectory)
        let externalIdentity = try filesystemIdentity(at: externalDirectory)
        let expected = try filesystemIdentity(at: backup)
        let descriptors = try D5DescriptorCommandFixture(
            current: current,
            updates: updates,
            transaction: transaction,
            staging: staging
        )
        defer { descriptors.close() }
        var observationCount = 0
        var swapped = false
        let command = D5UpdateInstallerDescriptorCommand(
            descriptors: descriptors.values,
            observe: { event in
                guard event == .beforeNamespaceMutation else { return }
                observationCount += 1
                guard observationCount == 2 else { return }
                let quarantine = try XCTUnwrap(
                    FileManager.default.contentsOfDirectory(atPath: current.path).first {
                        $0.hasPrefix(".nusto-update-quarantine-")
                    }
                )
                let capturedDirectory = current.appendingPathComponent(quarantine)
                    .appendingPathComponent("Contents/Empty", isDirectory: true)
                let result = capturedDirectory.path.withCString { source in
                    externalDirectory.path.withCString { destination in
                        renameatx_np(
                            AT_FDCWD,
                            source,
                            AT_FDCWD,
                            destination,
                            UInt32(RENAME_SWAP)
                        )
                    }
                }
                XCTAssertEqual(result, 0)
                swapped = true
            }
        )

        XCTAssertEqual(command.run(arguments: [
            "remove-backup",
            backupName,
            "\(expected.device):\(expected.inode)",
        ]), 1)
        XCTAssertTrue(swapped)
        let quarantine = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(atPath: current.path).first {
                $0.hasPrefix(".nusto-update-quarantine-")
            }
        )
        let capturedDirectory = current.appendingPathComponent(quarantine)
            .appendingPathComponent("Contents/Empty", isDirectory: true)
        XCTAssertEqual(try filesystemIdentity(at: capturedDirectory), externalIdentity)
        XCTAssertEqual(try filesystemIdentity(at: externalDirectory), nestedIdentity)
    }

    func testEvidenceFilesystemSessionKeepsSpawnSourcesAboveFixedDescriptorDestinations() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-d5-descriptor-collision-\(UUID())", isDirectory: true)
        let current = root.appendingPathComponent("Current", isDirectory: true)
        let updates = root.appendingPathComponent("Updates", isDirectory: true)
        let transaction = updates.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let staging = transaction.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sources = try D5DescriptorCommandFixture(
            current: current,
            updates: updates,
            transaction: transaction,
            staging: staging
        )
        defer { sources.close() }

        let session = try D5EvidenceFilesystemSession(
            current: sources.values.current,
            updates: sources.values.updates,
            transaction: sources.values.transaction,
            staging: sources.values.staging
        )
        let inheritedSources = [
            session.descriptors.current,
            session.descriptors.updates,
            session.descriptors.transaction,
            session.descriptors.staging,
        ]
        let fixedDestinations = Set([200, 201, 202, 203].map(Int32.init))

        XCTAssertEqual(Set(inheritedSources).count, 4)
        XCTAssertTrue(inheritedSources.allSatisfy { $0 >= 204 })
        XCTAssertTrue(Set(inheritedSources).isDisjoint(with: fixedDestinations))
    }

    func testEvidenceFilesystemSessionInitializationFailureClosesEveryPartialDuplicate() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-d5-descriptor-init-failure-\(UUID())", isDirectory: true)
        let current = root.appendingPathComponent("Current", isDirectory: true)
        let updates = root.appendingPathComponent("Updates", isDirectory: true)
        let transaction = updates.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let staging = transaction.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sources = try D5DescriptorCommandFixture(
            current: current,
            updates: updates,
            transaction: transaction,
            staging: staging
        )
        defer { sources.close() }
        var partialDuplicates: [Int32] = []
        var calls = 0

        XCTAssertThrowsError(try D5EvidenceFilesystemSession(
            current: sources.values.current,
            updates: sources.values.updates,
            transaction: sources.values.transaction,
            staging: sources.values.staging,
            duplicate: { source in
                calls += 1
                guard calls < 3 else {
                    errno = EMFILE
                    return -1
                }
                let duplicate = fcntl(source, F_DUPFD_CLOEXEC, 204)
                partialDuplicates.append(duplicate)
                return duplicate
            }
        ))
        XCTAssertEqual(partialDuplicates.count, 2)
        for descriptor in partialDuplicates {
            errno = 0
            XCTAssertEqual(fcntl(descriptor, F_GETFD), -1)
            XCTAssertEqual(errno, EBADF)
        }
    }



    @MainActor
    func testSuccessfulInstallCancellationAfterHelperLaunchReapsGroupBeforeDummy() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let source = try successfulInstallSource(fixture: fixture)
        let launcher = D5RecordingZshInstallLauncher()
        let task = Task { @MainActor in
            try await D5EvidenceHarness.runSuccessfulInstall(
                configuration: fixture.configuration,
                app: source.app,
                sourceAppURL: source.url,
                timeout: .seconds(30),
                launcher: launcher,
                afterHelperLaunch: { _ in
                    while true {
                        try Task.checkCancellation()
                        try await Task.sleep(for: .milliseconds(10))
                    }
                }
            )
        }
        for _ in 0..<3_000 where launcher.helperIdentity == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let helperIdentity = try XCTUnwrap(launcher.helperIdentity)

        task.cancel()
        do {
            _ = try await task.value
            XCTFail("cancelled successful-install handoff unexpectedly completed")
        } catch is CancellationError {
        } catch {
            XCTFail("unexpected cancellation error: \(error)")
        }

        XCTAssertEqual(launcher.waitForExitCallCount, 0)
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: helperIdentity.pid))
        errno = 0
        XCTAssertEqual(Darwin.kill(-helperIdentity.pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    @MainActor
    func testSuccessfulInstallInjectedPreWaitTimeoutReapsGroupWithoutWaitForExit() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let source = try successfulInstallSource(fixture: fixture)
        let launcher = D5RecordingZshInstallLauncher()

        do {
            _ = try await D5EvidenceHarness.runSuccessfulInstall(
                configuration: fixture.configuration,
                app: source.app,
                sourceAppURL: source.url,
                timeout: .seconds(30),
                launcher: launcher,
                afterHelperLaunch: { _ in throw D5InjectedPreWaitTimeout() }
            )
            XCTFail("injected pre-wait timeout unexpectedly completed")
        } catch is D5InjectedPreWaitTimeout {
        } catch {
            XCTFail("unexpected pre-wait timeout error: \(error)")
        }

        let helperIdentity = try XCTUnwrap(launcher.helperIdentity)
        XCTAssertEqual(launcher.waitForExitCallCount, 0)
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: helperIdentity.pid))
        errno = 0
        XCTAssertEqual(Darwin.kill(-helperIdentity.pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testEvidenceHelperCancellationKillsTermIgnoringProcessGroupAndReapsLeader() async throws {
        let fixture = try makeTermIgnoringHelperFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let launcher = D5RecordingZshInstallLauncher()
        let helper = try launcher.launch(scriptURL: fixture.script)
        defer {
            helper.terminate()
            helper.waitUntilExit()
        }
        let childIdentity = try await waitForProcessIdentity(in: fixture.childPID)
        let wait = Task {
            try await launcher.waitForExit(timeout: .seconds(30))
        }

        wait.cancel()
        do {
            _ = try await wait.value
            XCTFail("cancelled helper wait unexpectedly succeeded")
        } catch is CancellationError {
        } catch {
            XCTFail("unexpected cancellation error: \(error)")
        }

        XCTAssertNil(UpdateProcessIdentity.lookup(pid: helper.identity.pid))
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: childIdentity.pid))
        errno = 0
        XCTAssertEqual(Darwin.kill(-helper.identity.pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testEvidenceHelperTimeoutEscalatesToKillAndReapsTermIgnoringGroup() async throws {
        let fixture = try makeTermIgnoringHelperFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let launcher = D5RecordingZshInstallLauncher()
        let helper = try launcher.launch(scriptURL: fixture.script)
        defer {
            helper.terminate()
            helper.waitUntilExit()
        }
        let childIdentity = try await waitForProcessIdentity(in: fixture.childPID)

        do {
            _ = try await launcher.waitForExit(timeout: .milliseconds(50))
            XCTFail("timed out helper wait unexpectedly succeeded")
        } catch D5EvidenceHarnessError.helperDidNotExit {
        } catch {
            XCTFail("unexpected timeout error: \(error)")
        }

        XCTAssertNil(UpdateProcessIdentity.lookup(pid: helper.identity.pid))
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: childIdentity.pid))
        errno = 0
        XCTAssertEqual(Darwin.kill(-helper.identity.pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testEvidenceHelperKeepsExitedLeaderWaitableUntilDescendantsAreKilled() async throws {
        let fixture = try makeExitedLeaderHelperFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let observation = D5LeaderWaitableObservation()
        let launcher = D5RecordingZshInstallLauncher(observeCleanup: observation.observe)
        let helper = try launcher.launch(scriptURL: fixture.script)
        defer {
            helper.terminate()
            helper.waitUntilExit()
        }
        let childIdentity = try await waitForProcessIdentity(in: fixture.childPID)
        XCTAssertEqual(getpgid(childIdentity.pid), helper.identity.pid)
        try Data().write(to: fixture.allowLeaderExit)

        do {
            _ = try await launcher.waitForExit(timeout: .seconds(2))
            XCTFail("leader exit with a live descendant must not report clean success")
        } catch D5EvidenceHarnessError.helperDidNotExit {
        } catch {
            XCTFail("unexpected exited-leader error: \(error)")
        }

        XCTAssertTrue(observation.sawWaitableLeader)
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: helper.identity.pid))
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: childIdentity.pid))
        errno = 0
        XCTAssertEqual(Darwin.kill(-helper.identity.pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testEvidenceHelperCleanupFailureIsPropagatedInsteadOfSwallowed() async throws {
        let fixture = try makeTermIgnoringHelperFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let fault = D5OneShotCleanupFault()
        let launcher = D5RecordingZshInstallLauncher(observeCleanup: fault.observe)
        let helper = try launcher.launch(scriptURL: fixture.script)
        defer {
            helper.terminate()
            helper.waitUntilExit()
        }
        _ = try await waitForProcessIdentity(in: fixture.childPID)

        do {
            _ = try await launcher.waitForExit(timeout: .milliseconds(50))
            XCTFail("cleanup fault must replace the timeout with an explicit cleanup failure")
        } catch D5EvidenceHarnessError.helperCleanupFailed {
        } catch {
            XCTFail("unexpected cleanup propagation error: \(error)")
        }

        try launcher.terminateAndReapIfNeeded()
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: helper.identity.pid))
    }

    func testEvidenceHelperIdentityLookupFailureStillKillsAndReapsExactWaitableGroup() async throws {
        let fixture = try makeTermIgnoringHelperFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let lookup = D5FailAfterFirstLiveIdentityLookup()
        let launcher = D5RecordingZshInstallLauncher(
            lookupProcessIdentity: lookup.lookup
        )
        let helper = try launcher.launch(scriptURL: fixture.script)
        _ = try await waitForProcessIdentity(in: fixture.childPID)

        do {
            _ = try await launcher.waitForExit(timeout: .milliseconds(50))
            XCTFail("timed out helper wait unexpectedly succeeded")
        } catch D5EvidenceHarnessError.helperDidNotExit {
        } catch {
            XCTFail("identity lookup failure must not block exact-child group cleanup: \(error)")
        }

        XCTAssertNil(UpdateProcessIdentity.lookup(pid: helper.identity.pid))
        errno = 0
        XCTAssertEqual(Darwin.kill(-helper.identity.pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testEvidenceHelperLaunchIdentityFailureDrainsDescendantsBeforeReapingLeader() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-d5-helper-launch-identity-failure-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("helper.zsh")
        let leaderPIDURL = root.appendingPathComponent("leader.pid")
        let childPIDURL = root.appendingPathComponent("child.pid")
        try """
        #!/bin/zsh
        print -rn -- "$$" > \(InstallScriptBuilder.shellQuote(leaderPIDURL.path))
        /usr/bin/perl -MPOSIX=setsid -e '
          my $path = shift;
          my $pid = fork();
          die "fork failed" unless defined $pid;
          if ($pid == 0) {
            setsid();
            $SIG{TERM} = "IGNORE";
            kill "STOP", $$;
            sleep 1 while 1;
          }
          open my $fh, ">", $path or die "open failed";
          print $fh $pid;
          close $fh;
          sleep 1 while 1;
        ' \(InstallScriptBuilder.shellQuote(childPIDURL.path))
        """.write(to: script, atomically: false, encoding: .utf8)
        let launcher = D5RecordingZshInstallLauncher(
            lookupProcessIdentity: { _ in nil }
        )

        XCTAssertThrowsError(try launcher.launch(scriptURL: script)) { error in
            guard case D5EvidenceHarnessError.processIdentityMismatch = error else {
                return XCTFail("unexpected launch failure: \(error)")
            }
        }

        let leaderPID = try XCTUnwrap(Int32(String(decoding: Data(contentsOf: leaderPIDURL), as: UTF8.self)))
        let childPID = try XCTUnwrap(Int32(String(decoding: Data(contentsOf: childPIDURL), as: UTF8.self)))
        defer {
            _ = Darwin.kill(childPID, SIGKILL)
            for _ in 0..<100 where UpdateProcessIdentity.lookup(pid: childPID) != nil {
                usleep(10_000)
            }
        }
        XCTAssertTrue(processGroupPIDs(leaderPID).isEmpty)
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: childPID))
        errno = 0
        XCTAssertEqual(Darwin.kill(-leaderPID, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testEvidenceHelperTerminateRecordsCleanupFailureAndLauncherSurfacesItAfterRetry() async throws {
        let fixture = try makeTermIgnoringHelperFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let fault = D5OneShotCleanupFault()
        let launcher = D5RecordingZshInstallLauncher(observeCleanup: fault.observe)
        let helper = try XCTUnwrap(
            try launcher.launch(scriptURL: fixture.script) as? D5EvidenceProcessGroupHelper
        )
        _ = try await waitForProcessIdentity(in: fixture.childPID)

        helper.terminate()

        XCTAssertNotNil(helper.recordedCleanupFailure)
        XCTAssertThrowsError(try launcher.terminateAndReapIfNeeded()) { error in
            guard case D5EvidenceHarnessError.helperCleanupFailed = error else {
                return XCTFail("unexpected stored cleanup error: \(error)")
            }
        }
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: helper.identity.pid))
        XCTAssertNoThrow(try launcher.terminateAndReapIfNeeded())
    }

    func testEvidenceHelperWaitUntilExitRecordsReapFailureAndLauncherSurfacesIt() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-d5-helper-reap-fault-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("helper.zsh")
        try "#!/bin/zsh\nexit 0\n".write(to: script, atomically: false, encoding: .utf8)
        let fault = D5OneShotReapFault()
        let launcher = D5RecordingZshInstallLauncher(observeCleanup: fault.observe)
        let helper = try XCTUnwrap(
            try launcher.launch(scriptURL: script) as? D5EvidenceProcessGroupHelper
        )

        helper.waitUntilExit()

        XCTAssertNotNil(helper.recordedCleanupFailure)
        XCTAssertThrowsError(try launcher.terminateAndReapIfNeeded()) { error in
            guard case D5EvidenceHarnessError.helperCleanupFailed = error else {
                return XCTFail("unexpected stored reap error: \(error)")
            }
        }
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: helper.identity.pid))
    }

    @MainActor
    func testSuccessfulInstallPreWaitCleanupFailureIsExplicit() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let source = try successfulInstallSource(fixture: fixture)
        let fault = D5OneShotCleanupFault()
        let launcher = D5RecordingZshInstallLauncher(observeCleanup: fault.observe)

        do {
            _ = try await D5EvidenceHarness.runSuccessfulInstall(
                configuration: fixture.configuration,
                app: source.app,
                sourceAppURL: source.url,
                timeout: .seconds(30),
                launcher: launcher,
                afterHelperLaunch: { _ in throw D5InjectedPreWaitTimeout() }
            )
            XCTFail("pre-wait cleanup fault must be explicit")
        } catch D5EvidenceHarnessError.helperCleanupFailed {
        } catch {
            XCTFail("unexpected pre-wait cleanup error: \(error)")
        }

        try launcher.terminateAndReapIfNeeded()
        let identity = try XCTUnwrap(launcher.helperIdentity)
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: identity.pid))
    }

    @MainActor
    func testHelperCleanupFailureStillReapsBrokerBeforeReportingFailure() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let source = try successfulInstallSource(fixture: fixture)
        let fault = D5TargetedCleanupFault(mode: .groupSignal)
        let launcher = D5RecordingZshInstallLauncher(observeCleanup: fault.observe)

        do {
            _ = try await D5EvidenceHarness.runSuccessfulInstall(
                configuration: fixture.configuration,
                app: source.app,
                sourceAppURL: source.url,
                timeout: .seconds(30),
                launcher: launcher,
                afterHelperLaunch: { launcher in
                    fault.target(try XCTUnwrap(launcher.helperIdentity).pid)
                    throw D5InjectedPreWaitTimeout()
                }
            )
            XCTFail("helper cleanup fault unexpectedly completed")
        } catch D5EvidenceHarnessError.helperCleanupFailed {
        } catch {
            XCTFail("unexpected helper cleanup error: \(error)")
        }

        let broker = try XCTUnwrap(launcher.brokerIdentity)
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: broker.pid))
        try launcher.terminateAndReapIfNeeded()
        let helper = try XCTUnwrap(launcher.helperIdentity)
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: helper.pid))
    }

    func testSnapshotSpawnSourcesNormalizeFixedTargetsWithoutClosingBrokerOwner() throws {
        try withPreservedD5Descriptors([196, 197, 198]) {
            var rawPipe: [Int32] = [-1, -1]
            var rawSockets: [Int32] = [-1, -1]
            XCTAssertEqual(Darwin.pipe(&rawPipe), 0)
            XCTAssertEqual(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &rawSockets), 0)
            let highInput = fcntl(rawPipe[0], F_DUPFD_CLOEXEC, 512)
            let highWriter = fcntl(rawPipe[1], F_DUPFD_CLOEXEC, 512)
            let highBroker = fcntl(rawSockets[0], F_DUPFD_CLOEXEC, 512)
            let brokerPeer = fcntl(rawSockets[1], F_DUPFD_CLOEXEC, 512)
            rawPipe.forEach { close($0) }
            rawSockets.forEach { close($0) }
            defer { close(brokerPeer) }
            XCTAssertGreaterThanOrEqual(highInput, 512)
            XCTAssertGreaterThanOrEqual(highWriter, 512)
            XCTAssertGreaterThanOrEqual(highBroker, 512)
            XCTAssertGreaterThanOrEqual(brokerPeer, 512)
            XCTAssertEqual(dup2(highInput, 196), 196)
            XCTAssertEqual(dup2(highBroker, 197), 197)
            XCTAssertEqual(dup2(highWriter, 198), 198)
            close(highWriter)
            close(highBroker)
            close(highInput)

            let sources = try D5EvidenceProcessGroupHelper.normalizeSnapshotSpawnSources(
                input: 196,
                writer: 198,
                brokerSocket: 197
            )
            defer {
                close(sources.broker)
                close(sources.writer)
                close(sources.input)
            }

            XCTAssertEqual(Set([sources.input, sources.writer, sources.broker]).count, 3)
            XCTAssertTrue([sources.input, sources.writer, sources.broker].allSatisfy { $0 >= 204 })
            XCTAssertEqual(fcntl(196, F_GETFD), -1)
            XCTAssertEqual(fcntl(198, F_GETFD), -1)
            XCTAssertGreaterThanOrEqual(fcntl(197, F_GETFD), 0)
            var sent: UInt8 = 0xA5
            var received: UInt8 = 0
            XCTAssertEqual(Darwin.write(sources.writer, &sent, 1), 1)
            XCTAssertEqual(Darwin.read(sources.input, &received, 1), 1)
            XCTAssertEqual(received, sent)
            received = 0
            XCTAssertEqual(Darwin.write(sources.broker, &sent, 1), 1)
            XCTAssertEqual(Darwin.read(brokerPeer, &received, 1), 1)
            XCTAssertEqual(received, sent)
        }
    }

    func testSnapshotSpawnSourceNormalizationClosesPartialCopiesAndPipeSources() throws {
        var rawPipe: [Int32] = [-1, -1]
        var rawSockets: [Int32] = [-1, -1]
        XCTAssertEqual(Darwin.pipe(&rawPipe), 0)
        XCTAssertEqual(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &rawSockets), 0)
        defer {
            close(rawSockets[1])
            close(rawSockets[0])
        }
        var partialCopies: [Int32] = []
        var callCount = 0

        XCTAssertThrowsError(try D5EvidenceProcessGroupHelper.normalizeSnapshotSpawnSources(
            input: rawPipe[0],
            writer: rawPipe[1],
            brokerSocket: rawSockets[0],
            duplicate: { source in
                callCount += 1
                if callCount < 3 {
                    let copy = fcntl(source, F_DUPFD_CLOEXEC, 204)
                    partialCopies.append(copy)
                    return copy
                }
                errno = EMFILE
                return -1
            }
        ))

        XCTAssertEqual(callCount, 3)
        XCTAssertEqual(partialCopies.count, 2)
        XCTAssertEqual(fcntl(rawPipe[0], F_GETFD), -1)
        XCTAssertEqual(fcntl(rawPipe[1], F_GETFD), -1)
        XCTAssertGreaterThanOrEqual(fcntl(rawSockets[0], F_GETFD), 0)
        XCTAssertTrue(partialCopies.allSatisfy { fcntl($0, F_GETFD) == -1 })
    }

    @MainActor
    func testRunOutcomeSuppressesBrokerHandshakeFailureAfterExactLocalReap() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let source = try successfulInstallSource(fixture: fixture)
        let processes = D5SpawnedPIDRecorder()
        let launcher = D5RecordingZshInstallLauncher(
            brokerHandshakeObserver: { pid in
                processes.record(pid)
                throw D5InjectedHandshakeFailure()
            }
        )

        let outcome = await D5EvidenceHarness.runOutcome(
            configuration: fixture.configuration,
            appOverride: source.app,
            launcherOverride: launcher
        )

        XCTAssertEqual(outcome.publication, .suppressed)
        XCTAssertEqual(outcome.forcedExitStatus, D5EvidenceHarness.scenarioFailureExitStatus)
        XCTAssertEqual(processes.pids.count, 1)
        processes.pids.forEach { XCTAssertProcessExactlyReaped($0) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.outputURL.path))
    }

    @MainActor
    func testRunOutcomeSuppressesBrokerAuthorityFailureAfterExactLocalReap() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let source = try successfulInstallSource(fixture: fixture)
        let processes = D5SpawnedPIDRecorder()
        let launcher = D5RecordingZshInstallLauncher(
            brokerAuthorityObserver: { pid in
                processes.record(pid)
                throw D5InjectedAuthorityFailure()
            }
        )

        let outcome = await D5EvidenceHarness.runOutcome(
            configuration: fixture.configuration,
            appOverride: source.app,
            launcherOverride: launcher
        )

        XCTAssertEqual(outcome.publication, .suppressed)
        XCTAssertEqual(outcome.forcedExitStatus, D5EvidenceHarness.scenarioFailureExitStatus)
        XCTAssertEqual(processes.pids.count, 1)
        processes.pids.forEach { XCTAssertProcessExactlyReaped($0) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.outputURL.path))
    }

    @MainActor
    func testRunOutcomeSuppressesSnapshotWriteFailureAfterExactLocalReap() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let source = try successfulInstallSource(fixture: fixture)
        let processes = D5SpawnedPIDRecorder()
        let launcher = D5RecordingZshInstallLauncher(
            brokerHandshakeObserver: { processes.record($0) },
            snapshotWriteObserver: { pid in
                processes.record(pid)
                throw D5InjectedSnapshotWriteFailure()
            }
        )

        let outcome = await D5EvidenceHarness.runOutcome(
            configuration: fixture.configuration,
            appOverride: source.app,
            launcherOverride: launcher
        )

        XCTAssertEqual(outcome.publication, .suppressed)
        XCTAssertEqual(outcome.forcedExitStatus, D5EvidenceHarness.scenarioFailureExitStatus)
        XCTAssertEqual(processes.pids.count, 2)
        processes.pids.forEach { XCTAssertProcessExactlyReaped($0) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.outputURL.path))
    }

    @MainActor
    func testRunOutcomeSuppressesSnapshotIdentityFailureAfterExactLocalReap() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let source = try successfulInstallSource(fixture: fixture)
        let processes = D5SpawnedPIDRecorder()
        let lookup = D5FailAfterFirstLiveIdentityLookup()
        let launcher = D5RecordingZshInstallLauncher(
            lookupProcessIdentity: lookup.lookup,
            brokerHandshakeObserver: { processes.record($0) },
            snapshotWriteObserver: { processes.record($0) }
        )

        let outcome = await D5EvidenceHarness.runOutcome(
            configuration: fixture.configuration,
            appOverride: source.app,
            launcherOverride: launcher
        )

        XCTAssertEqual(outcome.publication, .suppressed)
        XCTAssertEqual(outcome.forcedExitStatus, D5EvidenceHarness.scenarioFailureExitStatus)
        XCTAssertEqual(processes.pids.count, 2)
        processes.pids.forEach { XCTAssertProcessExactlyReaped($0) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.outputURL.path))
    }

    @MainActor
    func testBrokerCleanupFailureIsExplicitAfterExactBrokerReap() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let source = try successfulInstallSource(fixture: fixture)
        let fault = D5TargetedCleanupFault(mode: .leaderReap)
        let launcher = D5RecordingZshInstallLauncher(observeCleanup: fault.observe)

        do {
            _ = try await D5EvidenceHarness.runSuccessfulInstall(
                configuration: fixture.configuration,
                app: source.app,
                sourceAppURL: source.url,
                timeout: .seconds(30),
                launcher: launcher,
                afterHelperLaunch: { launcher in
                    fault.target(try XCTUnwrap(launcher.brokerIdentity).pid)
                }
            )
            XCTFail("broker cleanup fault unexpectedly completed")
        } catch D5EvidenceHarnessError.helperCleanupFailed {
        } catch {
            XCTFail("unexpected broker cleanup error: \(error)")
        }

        let broker = try XCTUnwrap(launcher.brokerIdentity)
        let helper = try XCTUnwrap(launcher.helperIdentity)
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: broker.pid))
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: helper.pid))
        XCTAssertNoThrow(try launcher.terminateAndReapIfNeeded())
    }

    @MainActor
    func testRunOutcomeRetriesCleanupAndPublishesCompleteProcessEvidence() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let source = try successfulInstallSource(fixture: fixture)
        let fault = D5OneShotReapFault()
        let launcher = D5RecordingZshInstallLauncher(observeCleanup: fault.observe)

        let outcome = await D5EvidenceHarness.runOutcome(
            configuration: fixture.configuration,
            appOverride: source.app,
            launcherOverride: launcher
        )

        XCTAssertEqual(outcome.publication, .callerPublishes)
        XCTAssertEqual(outcome.result.status, .failure)
        XCTAssertNotNil(outcome.result.helperProcessIdentity)
        XCTAssertNotNil(outcome.result.helperExitStatus)
        XCTAssertNotNil(outcome.result.brokerProcessIdentity)
        XCTAssertNotNil(outcome.result.brokerExitStatus)
        try D5EvidenceResultStore.publish(outcome.result, to: fixture.outputURL)
        XCTAssertEqual(try D5EvidenceResultStore.load(fixture.outputURL), outcome.result)
    }

    @MainActor
    func testRunOutcomeSuppressesPublicationWhenExactCleanupCannotBeConfirmed() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let source = try successfulInstallSource(fixture: fixture)
        let fault = D5SwitchableReapFault()
        let launcher = D5RecordingZshInstallLauncher(observeCleanup: fault.observe)

        let outcome = await D5EvidenceHarness.runOutcome(
            configuration: fixture.configuration,
            appOverride: source.app,
            launcherOverride: launcher
        )

        XCTAssertEqual(outcome.publication, .suppressed)
        XCTAssertEqual(outcome.forcedExitStatus, D5EvidenceHarness.scenarioFailureExitStatus)
        XCTAssertNotNil(outcome.result.helperProcessIdentity)
        XCTAssertNotNil(outcome.result.brokerProcessIdentity)
        XCTAssertTrue(outcome.result.error?.contains("cleanup failed") == true)
        var publishCalls = 0
        let status = await D5EvidenceHarness.execute(
            configuration: fixture.configuration,
            runOutcome: { _ in outcome },
            publish: { _, _ in publishCalls += 1 }
        )
        XCTAssertEqual(status, D5EvidenceHarness.scenarioFailureExitStatus)
        XCTAssertEqual(publishCalls, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.outputURL.path))

        fault.disable()
        XCTAssertThrowsError(try launcher.terminateAndReapIfNeeded())
        XCTAssertNoThrow(try launcher.terminateAndReapIfNeeded())
        if let helper = launcher.helperIdentity {
            XCTAssertNil(UpdateProcessIdentity.lookup(pid: helper.pid))
        }
        if let broker = launcher.brokerIdentity {
            XCTAssertNil(UpdateProcessIdentity.lookup(pid: broker.pid))
        }
    }

    private func makeTermIgnoringHelperFixture() throws -> (
        root: URL,
        script: URL,
        childPID: URL
    ) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-d5-helper-group-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let script = root.appendingPathComponent("helper.zsh")
        let childPID = root.appendingPathComponent("child.pid")
        try """
        #!/bin/zsh
        trap '' TERM
        /bin/zsh -c 'trap "" TERM; kill -STOP $$; exit 99' &
        child=$!
        print -rn -- "$child" > \(InstallScriptBuilder.shellQuote(childPID.path))
        wait "$child"
        """.write(to: script, atomically: false, encoding: .utf8)
        return (root, script, childPID)
    }

    private func makeExitedLeaderHelperFixture() throws -> (
        root: URL,
        script: URL,
        childPID: URL,
        allowLeaderExit: URL
    ) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-d5-helper-exited-leader-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let script = root.appendingPathComponent("helper.zsh")
        let childPID = root.appendingPathComponent("child.pid")
        let allowLeaderExit = root.appendingPathComponent("allow-leader-exit")
        try """
        #!/bin/zsh
        /usr/bin/perl -e '
          my $path = shift;
          my $pid = fork();
          die "fork failed" unless defined $pid;
          if ($pid == 0) {
            $SIG{TERM} = "IGNORE";
            $SIG{HUP} = "IGNORE";
            kill "STOP", $$;
            sleep 1 while 1;
          }
          open my $fh, ">", $path or die "open failed";
          print $fh $pid;
          close $fh;
        ' \(InstallScriptBuilder.shellQuote(childPID.path))
        while [[ ! -e \(InstallScriptBuilder.shellQuote(allowLeaderExit.path)) ]]; do
          /bin/sleep 0.01
        done
        exit 0
        """.write(to: script, atomically: false, encoding: .utf8)
        return (root, script, childPID, allowLeaderExit)
    }

    private func waitForProcessIdentity(in pidURL: URL) async throws -> UpdateProcessIdentity {
        for _ in 0..<200 {
            if let data = try? Data(contentsOf: pidURL),
               let value = String(data: data, encoding: .utf8),
               let pid = Int32(value),
               let identity = UpdateProcessIdentity.lookup(pid: pid) {
                return identity
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw D5EvidenceHarnessError.processIdentityMismatch
    }

    private func processGroupPIDs(_ processGroupID: Int32) -> [Int32] {
        let probe = proc_listpids(
            UInt32(PROC_PGRP_ONLY),
            UInt32(bitPattern: processGroupID),
            nil,
            0
        )
        guard probe > 0 else { return [] }
        let stride = MemoryLayout<Int32>.stride
        var pids = [Int32](repeating: 0, count: Int(probe) / stride + 8)
        let written = pids.withUnsafeMutableBufferPointer { buffer in
            proc_listpids(
                UInt32(PROC_PGRP_ONLY),
                UInt32(bitPattern: processGroupID),
                buffer.baseAddress,
                Int32(buffer.count * stride)
            )
        }
        guard written > 0 else { return [] }
        return Array(pids.prefix(Int(written) / stride)).filter { $0 > 0 }
    }

    private func successfulInstallSource(
        fixture: D5HarnessFixture
    ) throws -> (url: URL, app: D5EvidenceResult.AppIdentity) {
        let sourceDirectory = fixture.runRoot.appendingPathComponent("Fixture", isDirectory: true)
        try FileManager.default.createDirectory(
            at: sourceDirectory,
            withIntermediateDirectories: false
        )
        let sourceAppURL = sourceDirectory.appendingPathComponent("Nusto.app", isDirectory: true)
        try FileManager.default.copyItem(at: Bundle.main.bundleURL, to: sourceAppURL)
        return (
            sourceAppURL,
            D5EvidenceResult.AppIdentity(
                bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
                executablePath: sourceAppURL.appendingPathComponent("Contents/MacOS/Nusto").path,
                processIdentity: try XCTUnwrap(UpdateProcessIdentity.current())
            )
        )
    }

    func testManagedResidualScannerClassifiesEveryExactSuccessfulInstallClass() throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let updates = fixture.configuration.updatesRoot
        let transaction = updates.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: transaction, withIntermediateDirectories: false)
        try Data(repeating: 1, count: 1).write(to: transaction.appendingPathComponent("update.zip"))
        try D5HarnessFixture.directory(
            transaction.appendingPathComponent("Staging", isDirectory: true),
            file: "Nusto.app/payload.bin",
            byteCount: 2
        )
        try Data(repeating: 3, count: 3).write(to: transaction.appendingPathComponent("install.zsh"))
        try D5HarnessFixture.directory(
            updates.appendingPathComponent(".transaction-lock", isDirectory: true),
            file: "manifest.json",
            byteCount: 4
        )
        try D5HarnessFixture.directory(
            updates.appendingPathComponent(".transaction-retired-\(UUID().uuidString)", isDirectory: true),
            file: "manifest.json",
            byteCount: 5
        )
        try D5HarnessFixture.directory(
            updates.appendingPathComponent(".transaction-candidate-\(UUID().uuidString)", isDirectory: true),
            file: "manifest.json",
            byteCount: 6
        )
        try Data(repeating: 7, count: 7).write(to: updates.appendingPathComponent(".transaction-candidates.json"))
        try Data(repeating: 8, count: 8).write(to: updates.appendingPathComponent(".update-finalization.json"))
        try Data(repeating: 9, count: 9).write(to: updates.appendingPathComponent(".legacy-update-sweep.json"))
        try D5HarnessFixture.directory(
            updates.appendingPathComponent(".Trash/\(UUID().uuidString)", isDirectory: true),
            file: "payload.bin",
            byteCount: 10
        )
        try Data(repeating: 11, count: 11).write(
            to: updates.appendingPathComponent(".transaction-candidates.capture.json")
        )
        try Data(repeating: 12, count: 12).write(
            to: updates.appendingPathComponent(".transaction-candidates.capture.tmp-invalid")
        )
        try Data(repeating: 13, count: 13).write(
            to: updates.appendingPathComponent(".transaction-candidates.tmp-invalid")
        )
        try Data(repeating: 14, count: 14).write(
            to: updates.appendingPathComponent(".transaction-candidates.json.tmp")
        )
        try Data(repeating: 15, count: 15).write(
            to: updates.appendingPathComponent(".transaction-candidates.quarantine-invalid")
        )
        try Data(repeating: 16, count: 16).write(
            to: updates.appendingPathComponent(".nusto-update-quarantine-invalid")
        )
        try Data(repeating: 17, count: 17).write(
            to: transaction.appendingPathComponent(".nusto-update-quarantine-invalid")
        )
        let current = fixture.runRoot.appendingPathComponent("Current", isDirectory: true)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)
        try Data(repeating: 18, count: 18).write(
            to: current.appendingPathComponent(".nusto-update-quarantine-invalid")
        )

        let residuals = try D5ManagedResidualScanner.measure(configuration: fixture.configuration)

        XCTAssertEqual(residuals[.archive], .init(count: 1, bytes: 1))
        XCTAssertEqual(residuals[.staging], .init(count: 1, bytes: 2))
        XCTAssertEqual(residuals[.installerScript], .init(count: 1, bytes: 3))
        XCTAssertEqual(residuals[.canonicalLock], .init(count: 1, bytes: 4))
        XCTAssertEqual(residuals[.retiredLock], .init(count: 1, bytes: 5))
        XCTAssertEqual(residuals[.candidateLock], .init(count: 6, bytes: 63))
        XCTAssertEqual(residuals[.finalizationJournal], .init(count: 1, bytes: 8))
        XCTAssertEqual(residuals[.legacyJournal], .init(count: 1, bytes: 9))
        XCTAssertEqual(residuals[.quarantine], .init(count: 5, bytes: 76))
    }

    func testManagedResidualScannerCountsStrictEmptyProductionJournalsAsPhysicalResiduals() throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let updates = fixture.configuration.updatesRoot
        let candidateURL = updates.appendingPathComponent(".transaction-candidates.json")
        let finalizationURL = updates.appendingPathComponent(".update-finalization.json")
        let emptyCandidate = try JSONEncoder().encode(UpdateCandidateJournal(records: []))
        let emptyFinalization = try JSONEncoder().encode(UpdateJournalProtocolV2.makeEnvelope(
            payload: UpdateFinalizationJournal(records: []),
            replacing: .missing
        ))
        try emptyCandidate.write(to: candidateURL)
        try emptyFinalization.write(to: finalizationURL)

        let residuals = try D5ManagedResidualScanner.measure(configuration: fixture.configuration)

        XCTAssertEqual(
            residuals[.candidateLock],
            .init(count: 1, bytes: Int64(emptyCandidate.count))
        )
        XCTAssertEqual(
            residuals[.finalizationJournal],
            .init(count: 1, bytes: Int64(emptyFinalization.count))
        )
    }

    func testManagedResidualScannerRejectsSymlinkInsteadOfFollowingOutsideRoot() throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let transaction = fixture.configuration.updatesRoot
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: transaction, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(
            at: transaction.appendingPathComponent("Staging"),
            withDestinationURL: URL(fileURLWithPath: "/Applications", isDirectory: true)
        )

        XCTAssertThrowsError(try D5ManagedResidualScanner.measure(configuration: fixture.configuration))
    }

    func testManagedResidualScannerRejectsJournalReplacementAfterOpeningBoundFile() throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let journal = fixture.configuration.updatesRoot
            .appendingPathComponent(".transaction-candidates.json")
        try Data("fixed".utf8).write(to: journal)
        var replaced = false

        XCTAssertThrowsError(try D5ManagedResidualScanner.measure(
            configuration: fixture.configuration,
            observe: { event in
                guard event == .regularFileOpened("Updates/.transaction-candidates.json"),
                      !replaced else { return }
                replaced = true
                try FileManager.default.removeItem(at: journal)
                try Data("replacement".utf8).write(to: journal)
            }
        ))
        XCTAssertTrue(replaced)
    }

    func testManagedResidualScannerRejectsChildInsertionAfterDirectoryEnumeration() throws {
        for target in ["Updates", "Updates/.Trash", "Updates/00000000-0000-0000-0000-000000000001"] {
            let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
            defer { fixture.remove() }
            let directory = fixture.configuration.runRoot.appendingPathComponent(target)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var inserted = false

            XCTAssertThrowsError(try D5ManagedResidualScanner.measure(
                configuration: fixture.configuration,
                observe: { event in
                    guard event == .directoryEnumerated(target), !inserted else { return }
                    inserted = true
                    try Data("late".utf8).write(
                        to: directory.appendingPathComponent("late-entry")
                    )
                }
            ), target)
            XCTAssertTrue(inserted, target)
        }
    }

    func testExactTerminatorRejectsPIDStartMismatchWithoutSignalling() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .interruptedDownload, outputName: "owner.json")
        defer { fixture.remove() }
        let child = try D5SleepProcess.spawn()
        defer { child.killAndReap() }
        let liveIdentity = try XCTUnwrap(child.identity)
        let mismatchedIdentity = UpdateProcessIdentity(
            pid: liveIdentity.pid,
            startSeconds: liveIdentity.startSeconds + 1,
            startMicroseconds: liveIdentity.startMicroseconds
        )
        let transactionID = UUID()
        try D5EvidenceResultStore.publish(
            fixture.result(
                status: .success,
                transactionID: transactionID,
                appProcessIdentity: mismatchedIdentity,
                observedPhase: .downloading,
                transactionCount: 1,
                disposition: .transactionOwner,
                error: nil
            ),
            configuration: fixture.configuration
        )
        let terminator = try fixture.configuration(role: .terminator, outputName: "terminator.json")
        var signalCalls = 0

        do {
            _ = try await D5EvidenceHarness.terminateRecordedOwner(
                configuration: terminator,
                signal: { _, _ in signalCalls += 1; return 0 },
                timeout: .milliseconds(100)
            )
            XCTFail("PID/start mismatch must fail before signalling")
        } catch {
            // Expected.
        }
        XCTAssertEqual(signalCalls, 0)
        XCTAssertEqual(UpdateProcessIdentity.lookup(pid: liveIdentity.pid), liveIdentity)
    }

    func testExactTerminatorKillsOnlyRecordedLiveSleepAndWaitsForAbsence() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .interruptedStaging, outputName: "owner.json")
        defer { fixture.remove() }
        let child = try D5SleepProcess.spawn()
        defer { child.killAndReap() }
        let identity = try XCTUnwrap(child.identity)
        let transactionID = UUID()
        try D5EvidenceResultStore.publish(
            fixture.result(
                status: .success,
                transactionID: transactionID,
                appProcessIdentity: identity,
                observedPhase: .staging,
                transactionCount: 1,
                disposition: .transactionOwner,
                error: nil
            ),
            configuration: fixture.configuration
        )
        let terminator = try fixture.configuration(role: .terminator, outputName: "terminator.json")
        let reap = Task.detached { child.process.waitUntilExit() }

        let result = try await D5EvidenceHarness.terminateRecordedOwner(
            configuration: terminator,
            timeout: .seconds(2)
        )
        await reap.value

        XCTAssertEqual(result.disposition, .terminated)
        XCTAssertEqual(result.targetProcessIdentity, identity)
        XCTAssertEqual(result.transactionID, transactionID)
        XCTAssertEqual(result.observedPhase, .staging)
        XCTAssertNil(UpdateProcessIdentity.lookup(pid: identity.pid))
    }

    func testExactTerminatorRechecksIdentityImmediatelyBeforeSignal() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .interruptedDownload, outputName: "owner.json")
        defer { fixture.remove() }
        let child = try D5SleepProcess.spawn()
        defer { child.killAndReap() }
        let identity = try XCTUnwrap(child.identity)
        let reused = UpdateProcessIdentity(
            pid: identity.pid,
            startSeconds: identity.startSeconds + 1,
            startMicroseconds: identity.startMicroseconds
        )
        try D5EvidenceResultStore.publish(
            fixture.result(
                status: .success,
                transactionID: UUID(),
                appProcessIdentity: identity,
                observedPhase: .downloading,
                transactionCount: 1,
                disposition: .transactionOwner,
                error: nil
            ),
            configuration: fixture.configuration
        )
        let terminator = try fixture.configuration(role: .terminator, outputName: "terminator.json")
        let lock = NSLock()
        var simulated = identity
        var signalCalls = 0

        do {
            _ = try await D5EvidenceHarness.terminateRecordedOwner(
                configuration: terminator,
                signal: { _, _ in signalCalls += 1; return 0 },
                identityLookup: { _ in lock.withLock { simulated } },
                beforeFinalIdentityCheck: { lock.withLock { simulated = reused } },
                timeout: .milliseconds(100)
            )
            XCTFail("PID reuse before signal must fail")
        } catch {
            // Expected.
        }

        XCTAssertEqual(signalCalls, 0)
        XCTAssertEqual(UpdateProcessIdentity.lookup(pid: identity.pid), identity)
    }

    func testTerminatorReturnsOnlyAfterCheckerReportsAbsent() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .interruptedDownload, outputName: "owner.json")
        defer { fixture.remove() }
        let child = try D5SleepProcess.spawn()
        defer { child.killAndReap() }
        let identity = try XCTUnwrap(child.identity)
        try D5EvidenceResultStore.publish(
            fixture.result(
                status: .success,
                transactionID: UUID(),
                appProcessIdentity: identity,
                observedPhase: .downloading,
                transactionCount: 1,
                disposition: .transactionOwner,
                error: nil
            ),
            configuration: fixture.configuration
        )
        let terminator = try fixture.configuration(role: .terminator, outputName: "terminator.json")
        let lock = NSLock()
        var statusCalls = 0

        let result = try await D5EvidenceHarness.terminateRecordedOwner(
            configuration: terminator,
            signal: { _, _ in 0 },
            processStatus: { _ in
                lock.withLock {
                    statusCalls += 1
                    return statusCalls < 3 ? .live(identity) : .absent
                }
            },
            timeout: .seconds(1)
        )

        XCTAssertEqual(result.disposition, .terminated)
        XCTAssertEqual(lock.withLock { statusCalls }, 3)
        XCTAssertEqual(UpdateProcessIdentity.lookup(pid: identity.pid), identity)
    }

    func testInterruptedRecoveryFinalizesOnlyManifestOwnedRootAndPreservesExactSentinels() async throws {
        for (scenario, phase) in [
            (D5EvidenceConfiguration.Scenario.interruptedDownload, UpdateTransactionPhase.downloading),
            (.interruptedStaging, .staging),
        ] {
            let fixture = try D5HarnessFixture.make(scenario: scenario, outputName: "owner.json")
            defer { fixture.remove() }
            let ownerProcess = try D5SleepProcess.spawn()
            defer { ownerProcess.killAndReap() }
            let ownerIdentity = try XCTUnwrap(ownerProcess.identity)
            let sentinels = try D5EvidenceHarness.seedInterruptedSentinels(configuration: fixture.configuration)
            let store = try UpdateArtifactStore(root: fixture.configuration.updatesRoot)
            let coordinator = try UpdateTransactionCoordinator(
                root: fixture.configuration.updatesRoot,
                ownerIdentity: ownerIdentity,
                identityChecker: LiveUpdateProcessIdentityChecker()
            )
            guard case .new(let lease) = try await coordinator.acquire(
                version: "9999.0.0",
                sha: String(repeating: "a", count: 64)
            ) else { return XCTFail("expected interrupted owner lease") }
            let transactionID = await lease.transactionID
            let transactionRoot = try store.allocate(transactionID: transactionID)
            _ = try await lease.registerOwnedArtifacts([transactionRoot], using: store)
            if phase == .staging {
                try await lease.transition(to: .staging)
                try FileManager.default.createDirectory(
                    at: transactionRoot.appendingPathComponent("Staging/Nusto.app/Contents", isDirectory: true),
                    withIntermediateDirectories: true
                )
                try D5BlockingExtractor.partialBytes.write(
                    to: transactionRoot.appendingPathComponent("Staging/Nusto.app/Contents/partial.bin")
                )
            } else {
                try D5BlockingDownloader.partialBytes.write(
                    to: transactionRoot.appendingPathComponent("update.zip")
                )
            }
            try D5EvidenceResultStore.publish(
                fixture.result(
                    status: .success,
                    transactionID: transactionID,
                    appProcessIdentity: ownerIdentity,
                    observedPhase: phase,
                    transactionCount: 1,
                    disposition: .transactionOwner,
                    sentinels: sentinels,
                    error: nil
                ),
                configuration: fixture.configuration
            )
            ownerProcess.killAndReap()
            XCTAssertNil(UpdateProcessIdentity.lookup(pid: ownerIdentity.pid))
            let recoveryConfiguration = try fixture.configuration(role: .recovery, outputName: "recovery.json")

            let result = try await D5EvidenceHarness.recoverInterruptedOwner(
                configuration: recoveryConfiguration
            )

            XCTAssertEqual(result.disposition, .recovered)
            XCTAssertEqual(result.transactionID, transactionID)
            XCTAssertEqual(result.observedPhase, phase)
            XCTAssertEqual(result.targetProcessIdentity, ownerIdentity)
            XCTAssertGreaterThan(result.finalizedObjects ?? 0, 0)
            XCTAssertEqual(result.sentinelSHA256, sentinels)
            XCTAssertFalse(FileManager.default.fileExists(atPath: transactionRoot.path))
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: fixture.configuration.updatesRoot.appendingPathComponent(".transaction-lock").path
            ))
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: D5EvidenceHarness.unownedSentinelRoot(configuration: fixture.configuration).path
            ))
        }
    }

    func testDualInstanceUsesOneProductionOwnedTransactionAndNeverAllocatesForContender() async throws {
        let fixture = try D5HarnessFixture.make(outputName: "owner.json")
        defer { fixture.remove() }
        let contenderConfiguration = try fixture.configuration(role: .contender, outputName: "contender.json")
        let ownerProcess = try D5SleepProcess.spawn()
        let contenderProcess = try D5SleepProcess.spawn()
        defer {
            ownerProcess.killAndReap()
            contenderProcess.killAndReap()
        }
        let ownerIdentity = try XCTUnwrap(ownerProcess.identity)
        let contenderIdentity = try XCTUnwrap(contenderProcess.identity)
        XCTAssertNotEqual(ownerIdentity, contenderIdentity)

        let pair = try await D5EvidenceHarness.exerciseDualInstance(
            ownerConfiguration: fixture.configuration,
            contenderConfiguration: contenderConfiguration,
            ownerIdentity: ownerIdentity,
            contenderIdentity: contenderIdentity
        )

        XCTAssertEqual(pair.owner.disposition, .transactionOwner)
        XCTAssertTrue(pair.contender.disposition == .busy || pair.contender.disposition == .ambiguous)
        XCTAssertEqual(pair.owner.transactionID, pair.contender.transactionID)
        XCTAssertEqual(pair.owner.transactionCount, 1)
        XCTAssertEqual(pair.contender.transactionCount, 1)
        let transactionID = try XCTUnwrap(pair.owner.transactionID)
        let entries = try FileManager.default.contentsOfDirectory(
            at: fixture.configuration.updatesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        )
        let canonicalRoots = entries.filter { UUID(uuidString: $0.lastPathComponent)?.uuidString == $0.lastPathComponent }
        XCTAssertEqual(canonicalRoots.map(\.lastPathComponent), [transactionID.uuidString])
        let manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: fixture.configuration.updatesRoot
                .appendingPathComponent(".transaction-lock/manifest.json"))
        )
        XCTAssertEqual(manifest.owner, ownerIdentity)
        XCTAssertEqual(manifest.transactionID, transactionID)
        XCTAssertEqual(manifest.quarantineRecords.map(\.originalRelativeName), [transactionID.uuidString])
    }

    func testEvidenceResultRoundTripsEveryClosedFieldAndExactConfigurationEcho() throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let transactionID = UUID(uuidString: "A9913505-DCD1-47CE-A70A-D6A92D96E913")!
        let result = fixture.result(
            status: .failure,
            transactionID: transactionID,
            targetProcessIdentity: .init(pid: 992, startSeconds: 124, startMicroseconds: 457),
            observedPhase: .staging,
            transactionCount: 1,
            finalizedObjects: 2,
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
        XCTAssertEqual(result.targetProcessIdentity, .init(pid: 992, startSeconds: 124, startMicroseconds: 457))
        XCTAssertNil(result.helperProcessIdentity)
        XCTAssertNil(result.helperExitStatus)
        XCTAssertEqual(result.observedPhase, .staging)
        XCTAssertEqual(result.transactionCount, 1)
        XCTAssertEqual(result.finalizedObjects, 2)
        XCTAssertEqual(result.disposition, .transactionOwner)
        XCTAssertEqual(result.sentinelSHA256["unrelated.bin"], String(repeating: "a", count: 64))
        XCTAssertEqual(result.residuals[.archive], .init(count: 2, bytes: 41))
        XCTAssertTrue(result.isolation.defaultUpdatesResolverUnused)

        try D5EvidenceResultStore.publish(result, to: fixture.outputURL)
        XCTAssertEqual(try D5EvidenceResultStore.load(fixture.outputURL), result)
    }

    func testEvidenceResultRejectsIncompleteSuccessfulInstallCrossFields() throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let complete = fixture.completedInstallResult()
        let validURL = fixture.outputURL.deletingLastPathComponent().appendingPathComponent("complete.json")
        try D5EvidenceResultStore.publish(complete, to: validURL)
        XCTAssertEqual(try D5EvidenceResultStore.load(validURL), complete)
        let valid = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: validURL)) as? [String: Any]
        )

        var mutations: [[String: Any]] = []
        for (key, value) in [
            ("status", "failure"),
            ("disposition", NSNull()),
            ("transactionID", NSNull()),
            ("targetProcessIdentity", NSNull()),
            ("helperProcessIdentity", NSNull()),
            ("helperExitStatus", NSNull()),
            ("helperExitStatus", 1),
            ("brokerProcessIdentity", NSNull()),
            ("brokerExitStatus", NSNull()),
            ("brokerExitStatus", 1),
            ("observedPhase", "downloading"),
            ("transactionCount", 2),
            ("finalizedObjects", NSNull()),
            ("error", "partial install"),
        ] as [(String, Any)] {
            var mutation = valid
            mutation[key] = value
            mutations.append(mutation)
        }
        var sentinel = valid
        sentinel["sentinelSHA256"] = ["unexpected": String(repeating: "a", count: 64)]
        mutations.append(sentinel)
        var missingResidual = valid
        var residuals = missingResidual["residuals"] as! [String: Any]
        residuals.removeValue(forKey: D5EvidenceResult.ResidualClass.archive.rawValue)
        missingResidual["residuals"] = residuals
        mutations.append(missingResidual)
        var nonZeroResidual = valid
        residuals = nonZeroResidual["residuals"] as! [String: Any]
        residuals[D5EvidenceResult.ResidualClass.archive.rawValue] = ["count": 1, "bytes": 0]
        nonZeroResidual["residuals"] = residuals
        mutations.append(nonZeroResidual)
        for key in [
            "rootValidated", "bundleIdentifierValidated", "updatesRootIsolated",
            "defaultUpdatesResolverUnused", "applicationsDirectoryUntouched",
            "userApplicationSupportUntouched", "currentAppBelowRunRoot",
            "stagedAppBelowRunRoot", "relaunchExecutableInjected",
        ] {
            var mutation = valid
            var isolation = mutation["isolation"] as! [String: Any]
            isolation[key] = false
            mutation["isolation"] = isolation
            mutations.append(mutation)
        }

        for (index, mutation) in mutations.enumerated() {
            let url = fixture.outputURL.deletingLastPathComponent()
                .appendingPathComponent("incomplete-install-\(index).json")
            try JSONSerialization.data(withJSONObject: mutation, options: [.sortedKeys]).write(to: url)
            XCTAssertThrowsError(try D5EvidenceResultStore.load(url), "mutation \(index)")
        }

        let ordinary = try D5HarnessFixture.make()
        defer { ordinary.remove() }
        let ordinaryObject = try ordinary.encodedResultObject()
        var invalidInstalled = ordinaryObject
        invalidInstalled["disposition"] = D5EvidenceResult.Disposition.installed.rawValue
        let invalidURL = ordinary.outputURL.deletingLastPathComponent().appendingPathComponent("installed.json")
        try JSONSerialization.data(withJSONObject: invalidInstalled, options: [.sortedKeys]).write(to: invalidURL)
        XCTAssertThrowsError(try D5EvidenceResultStore.load(invalidURL))

        var invalidOrdinaryHelper = ordinaryObject
        invalidOrdinaryHelper["helperProcessIdentity"] = [
            "pid": 993,
            "startSeconds": 125,
            "startMicroseconds": 458,
        ]
        invalidOrdinaryHelper["helperExitStatus"] = 0
        let ordinaryHelperURL = ordinary.outputURL.deletingLastPathComponent()
            .appendingPathComponent("ordinary-helper.json")
        try JSONSerialization.data(withJSONObject: invalidOrdinaryHelper, options: [.sortedKeys])
            .write(to: ordinaryHelperURL)
        XCTAssertThrowsError(try D5EvidenceResultStore.load(ordinaryHelperURL))

        var invalidOrdinaryResidual = ordinaryObject
        invalidOrdinaryResidual["residuals"] = ["archive": ["count": 1, "bytes": 1]]
        let residualURL = ordinary.outputURL.deletingLastPathComponent().appendingPathComponent("residual.json")
        try JSONSerialization.data(withJSONObject: invalidOrdinaryResidual, options: [.sortedKeys]).write(to: residualURL)
        XCTAssertThrowsError(try D5EvidenceResultStore.load(residualURL))

        var invalidOrdinaryIsolation = ordinaryObject
        var ordinaryIsolation = invalidOrdinaryIsolation["isolation"] as! [String: Any]
        ordinaryIsolation["currentAppBelowRunRoot"] = true
        invalidOrdinaryIsolation["isolation"] = ordinaryIsolation
        let isolationURL = ordinary.outputURL.deletingLastPathComponent().appendingPathComponent("isolation.json")
        try JSONSerialization.data(withJSONObject: invalidOrdinaryIsolation, options: [.sortedKeys]).write(to: isolationURL)
        XCTAssertThrowsError(try D5EvidenceResultStore.load(isolationURL))
    }

    func testEvidenceResultFailurePreservesOnlyCompleteHelperAndBrokerTuples() throws {
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }
        let helper = UpdateProcessIdentity(pid: 993, startSeconds: 125, startMicroseconds: 458)
        let broker = UpdateProcessIdentity(pid: 994, startSeconds: 126, startMicroseconds: 459)
        let complete = fixture.result(
            status: .failure,
            helperProcessIdentity: helper,
            helperExitStatus: 143,
            brokerProcessIdentity: broker,
            brokerExitStatus: 0,
            disposition: .ambiguous,
            error: "injected failure"
        )
        try D5EvidenceResultStore.publish(complete, to: fixture.outputURL)
        XCTAssertEqual(try D5EvidenceResultStore.load(fixture.outputURL), complete)

        let valid = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fixture.outputURL)) as? [String: Any]
        )
        for key in ["helperExitStatus", "brokerProcessIdentity", "brokerExitStatus"] {
            var incomplete = valid
            incomplete[key] = NSNull()
            let url = fixture.outputURL.deletingLastPathComponent()
                .appendingPathComponent("incomplete-process-\(key).json")
            try JSONSerialization.data(withJSONObject: incomplete, options: [.sortedKeys]).write(to: url)
            XCTAssertThrowsError(try D5EvidenceResultStore.load(url), key)
        }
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

    func testEvidenceResultRejectsInvalidExtendedRecoveryFieldsAndEncodesNilExplicitly() throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }

        for invalid in [
            fixture.result(targetProcessIdentity: .init(pid: 0, startSeconds: 1, startMicroseconds: 0)),
            fixture.result(targetProcessIdentity: .init(pid: 1, startSeconds: 0, startMicroseconds: 0)),
            fixture.result(targetProcessIdentity: .init(pid: 1, startSeconds: 1, startMicroseconds: 1_000_000)),
            fixture.result(transactionCount: -1),
            fixture.result(finalizedObjects: -1),
        ] {
            XCTAssertThrowsError(try D5EvidenceResultStore.publish(invalid, to: fixture.outputURL))
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.outputURL.path))
        }

        let nilURL = fixture.outputURL.deletingLastPathComponent().appendingPathComponent("nil-fields.json")
        try D5EvidenceResultStore.publish(fixture.result(), to: nilURL)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: nilURL)) as? [String: Any])
        for key in ["targetProcessIdentity", "observedPhase", "transactionCount", "finalizedObjects"] {
            XCTAssertTrue(object[key] is NSNull, key)
        }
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
        let processIdentity = try XCTUnwrap(UpdateProcessIdentity.current())
        let invalidApp = D5EvidenceResult.AppIdentity(
            bundleIdentifier: "invalid.test.bundle",
            executablePath: "/invalid/test/executable",
            processIdentity: processIdentity
        )
        let legal: [D5EvidenceConfiguration.Scenario: Set<D5EvidenceConfiguration.Role>] = [
            .dualInstance: [.owner, .contender],
            .interruptedDownload: [.owner, .terminator, .recovery],
            .interruptedStaging: [.owner, .terminator, .recovery],
            .legacySweep: [.sweep],
            .successfulInstall: [.install],
        ]

        let roles: [D5EvidenceConfiguration.Role] = [.owner, .contender, .terminator, .recovery, .sweep, .install]
        let implementedPairs: Set<String> = [
            "dualInstance/owner", "dualInstance/contender",
            "interruptedDownload/owner", "interruptedDownload/terminator", "interruptedDownload/recovery",
            "interruptedStaging/owner", "interruptedStaging/terminator", "interruptedStaging/recovery",
            "legacySweep/sweep",
            "successfulInstall/install",
        ]
        for scenario in D5EvidenceConfiguration.Scenario.allCases {
            for role in roles {
                let fixture = try D5HarnessFixture.make(scenario: scenario, role: role)
                defer { fixture.remove() }
                let result = await D5EvidenceHarness.runOutcome(
                    configuration: fixture.configuration,
                    appOverride: invalidApp
                ).result
                XCTAssertEqual(result.configuration.updatesRoot, fixture.configuration.updatesRoot.path)
                XCTAssertTrue(result.isolation.defaultUpdatesResolverUnused)
                let pair = "\(scenario.rawValue)/\(role.rawValue)"
                if implementedPairs.contains(pair) {
                    XCTAssertEqual(result.status, .failure, pair)
                    XCTAssertEqual(result.disposition, .ambiguous, pair)
                    XCTAssertTrue(result.error?.contains("invalidConfiguration") == true, pair)
                } else if legal[scenario, default: []].contains(role) {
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
        let fixture = try D5HarnessFixture.make(scenario: .successfulInstall, role: .install)
        defer { fixture.remove() }

        let status = await D5EvidenceHarness.execute(configuration: fixture.configuration)

        XCTAssertEqual(status, D5EvidenceHarness.scenarioFailureExitStatus)
        let result = try D5EvidenceResultStore.load(fixture.outputURL)
        XCTAssertEqual(result.status, .failure)
        XCTAssertEqual(result.disposition, .ambiguous)
        XCTAssertTrue(result.error?.contains("invalidConfiguration") == true)
        XCTAssertEqual(result.scenario, .successfulInstall)
        XCTAssertEqual(result.role, .install)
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

    func testBlockingOwnerPrepublishesBeforeGateAndExecuteDoesNotPublishTwice() async throws {
        let fixture = try D5HarnessFixture.make(outputName: "owner.json")
        defer { fixture.remove() }
        let expected = fixture.result(status: .success, disposition: .transactionOwner, error: nil)
        let lock = NSLock()
        var outerPublishCalls = 0
        let task = Task {
            await D5EvidenceHarness.execute(
                configuration: fixture.configuration,
                runOutcome: { configuration in
                    do {
                        try D5EvidenceResultStore.publish(expected, configuration: configuration)
                        try D5EvidenceGateStore.publishStart(configuration: configuration)
                        try await D5EvidenceGateStore.waitForContinue(
                            configuration: configuration,
                            timeout: .seconds(2)
                        )
                    } catch {
                        XCTFail("blocking owner orchestration failed: \(error)")
                    }
                    return .init(result: expected, publication: .alreadyPublished)
                },
                publish: { _, _ in lock.withLock { outerPublishCalls += 1 } }
            )
        }

        try await D5EvidenceGateStore.waitForStart(
            configuration: fixture.configuration,
            timeout: .seconds(2)
        )
        XCTAssertEqual(try D5EvidenceResultStore.load(configuration: fixture.configuration), expected)
        try D5EvidenceGateStore.publishContinue(configuration: fixture.configuration)

        let status = await task.value
        XCTAssertEqual(status, 0)
        XCTAssertEqual(lock.withLock { outerPublishCalls }, 0)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: fixture.outputURL.deletingLastPathComponent().path)
                .filter { $0 == "owner.json" },
            ["owner.json"]
        )
    }

    func testBlockingOwnerPostPublicationFailureKeepsEvidenceButReturnsNonzero() async throws {
        let fixture = try D5HarnessFixture.make(outputName: "owner.json")
        defer { fixture.remove() }
        let expected = fixture.result(status: .success, disposition: .transactionOwner, error: nil)

        let status = await D5EvidenceHarness.execute(
            configuration: fixture.configuration,
            runOutcome: { configuration in
                do {
                    try D5EvidenceResultStore.publish(expected, configuration: configuration)
                } catch {
                    XCTFail("prepublication failed: \(error)")
                }
                return .init(
                    result: expected,
                    publication: .alreadyPublished,
                    forcedExitStatus: D5EvidenceHarness.scenarioFailureExitStatus
                )
            },
            publish: { _, _ in XCTFail("must not republish after orchestration failure") }
        )

        XCTAssertEqual(status, D5EvidenceHarness.scenarioFailureExitStatus)
        XCTAssertEqual(try D5EvidenceResultStore.load(configuration: fixture.configuration), expected)
    }

    func testActualInterruptedControllerPathReturnsNonzeroWhenGateFailsAfterResultPublication() async throws {
        let fixture = try D5HarnessFixture.make(
            scenario: .interruptedDownload,
            outputName: "owner.json"
        )
        defer { fixture.remove() }
        try D5EvidenceGateStore.publishStart(configuration: fixture.configuration)
        let identity = try XCTUnwrap(UpdateProcessIdentity.current())
        let app = D5EvidenceResult.AppIdentity(
            bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
            executablePath: fixture.runRoot.appendingPathComponent("Nusto.app/Contents/MacOS/Nusto").path,
            processIdentity: identity
        )

        let status = await D5EvidenceHarness.execute(
            configuration: fixture.configuration,
            runOutcome: {
                await D5EvidenceHarness.runOutcome(
                    configuration: $0,
                    appOverride: app
                )
            },
            publish: { try D5EvidenceResultStore.publish($0, configuration: $1) }
        )

        XCTAssertEqual(status, D5EvidenceHarness.scenarioFailureExitStatus)
        let owner = try D5EvidenceResultStore.load(configuration: fixture.configuration)
        XCTAssertEqual(owner.status, .success)
        XCTAssertEqual(owner.disposition, .transactionOwner)
        XCTAssertEqual(owner.observedPhase, .downloading)
        XCTAssertEqual(owner.app.processIdentity, identity)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: fixture.outputURL.deletingLastPathComponent().path)
                .filter { $0 == "owner.json" },
            ["owner.json"]
        )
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
        let processIdentity = try XCTUnwrap(UpdateProcessIdentity.current())
        let invalidApp = D5EvidenceResult.AppIdentity(
            bundleIdentifier: "invalid.test.bundle",
            executablePath: "/invalid/test/executable",
            processIdentity: processIdentity
        )
        let publishStatus = await D5EvidenceHarness.execute(
            configuration: publishFixture.configuration,
            run: {
                await D5EvidenceHarness.runOutcome(
                    configuration: $0,
                    appOverride: invalidApp
                ).result
            },
            publish: { try D5EvidenceResultStore.publish($0, configuration: $1) }
        )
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

    func testGatePublicationIsExclusiveAndAuthorityBoundToRetainedParent() throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }

        try D5EvidenceGateStore.publishStart(configuration: fixture.configuration)
        XCTAssertThrowsError(try D5EvidenceGateStore.publishStart(configuration: fixture.configuration))
        let attributes = try FileManager.default.attributesOfItem(atPath: fixture.startGateURL.path)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeRegular)
        XCTAssertEqual(attributes[.ownerAccountID] as? NSNumber, NSNumber(value: getuid()))

        let gates = fixture.runRoot.appendingPathComponent("Gates", isDirectory: true)
        let displaced = fixture.runRoot.appendingPathComponent("Gates-old", isDirectory: true)
        try FileManager.default.moveItem(at: gates, to: displaced)
        try FileManager.default.createDirectory(at: gates, withIntermediateDirectories: false)

        XCTAssertThrowsError(try fixture.configuration.requireCurrentAuthority())
        XCTAssertThrowsError(try D5EvidenceGateStore.publishContinue(configuration: fixture.configuration))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.continueGateURL.path))
    }

    func testGateFailureBeforeAtomicRenameLeavesNoFinalOrTemporaryFile() throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }

        XCTAssertThrowsError(try D5EvidenceGateStore.publishStart(
            configuration: fixture.configuration,
            beforeRename: { throw D5InjectedPublicationFailure() }
        ))

        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.startGateURL.path))
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: fixture.startGateURL.deletingLastPathComponent().path)
                .filter { $0.hasPrefix(".d5-gate-") && $0.hasSuffix(".tmp") },
            []
        )
    }

    func testGateWaitCannotObservePartialTemporaryPublication() async throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }
        let beforeRename = expectation(description: "gate bytes durable before rename")
        let releaseRename = DispatchSemaphore(value: 0)
        let publish = Task.detached {
            try D5EvidenceGateStore.publishStart(
                configuration: fixture.configuration,
                beforeRename: {
                    beforeRename.fulfill()
                    releaseRename.wait()
                }
            )
        }
        await fulfillment(of: [beforeRename], timeout: 2)

        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.startGateURL.path))
        do {
            try await D5EvidenceGateStore.waitForStart(
                configuration: fixture.configuration,
                timeout: .milliseconds(50)
            )
            XCTFail("waiter must not observe a temporary partial gate")
        } catch {
            // Expected timeout while only the temporary file exists.
        }
        releaseRename.signal()
        try await publish.value
        try await D5EvidenceGateStore.waitForStart(
            configuration: fixture.configuration,
            timeout: .seconds(1)
        )
    }

    func testGateWaitRejectsParentReplacementInsteadOfFallingBackToPath() async throws {
        let fixture = try D5HarnessFixture.make()
        defer { fixture.remove() }
        let gates = fixture.runRoot.appendingPathComponent("Gates", isDirectory: true)
        let displaced = fixture.runRoot.appendingPathComponent("Gates-old", isDirectory: true)
        try FileManager.default.moveItem(at: gates, to: displaced)
        try FileManager.default.createDirectory(at: gates, withIntermediateDirectories: false)
        try Data(fixture.configuration.runID.uuidString.utf8).write(to: fixture.continueGateURL)

        do {
            try await D5EvidenceGateStore.waitForContinue(
                configuration: fixture.configuration,
                timeout: .milliseconds(100)
            )
            XCTFail("replacement gate path must not satisfy retained authority")
        } catch {
            XCTAssertFalse(error is CancellationError)
        }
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

    func testInterruptedObservationRejectsExtraOwnershipRecord() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .interruptedDownload)
        defer { fixture.remove() }
        let prepared = try await prepareObservationTransaction(fixture: fixture, phase: .downloading)
        let extraID = UUID()
        let extraRoot = try prepared.store.allocate(transactionID: extraID)
        _ = try await prepared.lease.registerOwnedArtifacts([extraRoot], using: prepared.store)

        XCTAssertThrowsError(try D5EvidenceScenarioFiles.observation(
            archiveURL: prepared.archiveURL,
            expectedPhase: .downloading,
            stagedAppURL: nil
        ))
    }

    func testInterruptedObservationRejectsSecondCanonicalUUIDRoot() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .interruptedDownload)
        defer { fixture.remove() }
        let prepared = try await prepareObservationTransaction(fixture: fixture, phase: .downloading)
        try FileManager.default.createDirectory(
            at: fixture.configuration.updatesRoot.appendingPathComponent(UUID().uuidString),
            withIntermediateDirectories: false
        )

        XCTAssertThrowsError(try D5EvidenceScenarioFiles.observation(
            archiveURL: prepared.archiveURL,
            expectedPhase: .downloading,
            stagedAppURL: nil
        ))
    }

    func testInterruptedObservationRejectsWrongStagedAppURL() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .interruptedStaging)
        defer { fixture.remove() }
        let prepared = try await prepareObservationTransaction(fixture: fixture, phase: .staging)
        let wrong = prepared.transactionRoot.appendingPathComponent("Staging/Other.app", isDirectory: true)
        try FileManager.default.createDirectory(at: wrong, withIntermediateDirectories: false)

        XCTAssertThrowsError(try D5EvidenceScenarioFiles.observation(
            archiveURL: prepared.archiveURL,
            expectedPhase: .staging,
            stagedAppURL: wrong
        ))
    }

    func testInterruptedObservationRejectsReplacedTransactionRootInode() async throws {
        let fixture = try D5HarnessFixture.make(scenario: .interruptedDownload)
        defer { fixture.remove() }
        let prepared = try await prepareObservationTransaction(fixture: fixture, phase: .downloading)
        let displaced = fixture.configuration.updatesRoot
            .appendingPathComponent("displaced-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.moveItem(at: prepared.transactionRoot, to: displaced)
        try FileManager.default.createDirectory(at: prepared.transactionRoot, withIntermediateDirectories: false)
        try D5BlockingDownloader.partialBytes.write(to: prepared.archiveURL)

        XCTAssertThrowsError(try D5EvidenceScenarioFiles.observation(
            archiveURL: prepared.archiveURL,
            expectedPhase: .downloading,
            stagedAppURL: nil
        ))
    }

    private func prepareObservationTransaction(
        fixture: D5HarnessFixture,
        phase: UpdateTransactionPhase
    ) async throws -> (
        store: UpdateArtifactStore,
        coordinator: UpdateTransactionCoordinator,
        lease: UpdateTransactionLease,
        transactionRoot: URL,
        archiveURL: URL
    ) {
        let identity = try XCTUnwrap(UpdateProcessIdentity.current())
        let store = try UpdateArtifactStore(root: fixture.configuration.updatesRoot)
        let coordinator = try UpdateTransactionCoordinator(
            root: fixture.configuration.updatesRoot,
            ownerIdentity: identity,
            identityChecker: LiveUpdateProcessIdentityChecker()
        )
        guard case .new(let lease) = try await coordinator.acquire(
            version: "9999.0.0",
            sha: String(repeating: "a", count: 64)
        ) else { throw D5InjectedObservationSetupFailure() }
        let transactionID = await lease.transactionID
        let transactionRoot = try store.allocate(transactionID: transactionID)
        let records = try await lease.registerOwnedArtifacts([transactionRoot], using: store)
        let record = try XCTUnwrap(records.first)
        let archiveURL = transactionRoot.appendingPathComponent("update.zip")
        try D5BlockingDownloader.partialBytes.write(to: archiveURL)
        if phase == .staging {
            try await lease.transition(to: .staging)
            _ = try store.createOwnedDirectory(named: "Staging", under: record)
            try FileManager.default.createDirectory(
                at: transactionRoot.appendingPathComponent("Staging/Nusto.app", isDirectory: true),
                withIntermediateDirectories: false
            )
        }
        return (store, coordinator, lease, transactionRoot, archiveURL)
    }
}

private struct D5InjectedPublicationFailure: Error {}
private struct D5InjectedPause: Error {}
private struct D5InjectedObservationSetupFailure: Error {}
private struct D5InjectedPreWaitTimeout: Error {}
private struct D5InjectedCleanupFailure: Error {}
private struct D5InjectedHandshakeFailure: Error {}
private struct D5InjectedAuthorityFailure: Error {}
private struct D5InjectedSnapshotWriteFailure: Error {}

private final class D5SpawnedPIDRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedPIDs: [Int32] = []

    var pids: [Int32] { lock.withLock { storedPIDs } }

    func record(_ pid: Int32) {
        lock.withLock {
            if !storedPIDs.contains(pid) { storedPIDs.append(pid) }
        }
    }
}

private func XCTAssertProcessExactlyReaped(
    _ pid: Int32,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    XCTAssertNil(UpdateProcessIdentity.lookup(pid: pid), file: file, line: line)
    var status: Int32 = 0
    errno = 0
    XCTAssertEqual(waitpid(pid, &status, WNOHANG), -1, file: file, line: line)
    XCTAssertEqual(errno, ECHILD, file: file, line: line)
    errno = 0
    XCTAssertEqual(Darwin.kill(-pid, 0), -1, file: file, line: line)
    XCTAssertEqual(errno, ESRCH, file: file, line: line)
}

private func filesystemIdentity(at url: URL) throws -> UpdateFilesystemIdentity {
    var info = stat()
    guard url.path.withCString({ lstat($0, &info) }) == 0 else {
        throw D5InjectedCleanupFailure()
    }
    return UpdateFilesystemIdentity(
        device: UInt64(bitPattern: Int64(info.st_dev)),
        inode: UInt64(info.st_ino)
    )
}

private final class D5DescriptorCommandFixture {
    let values: D5UpdateInstallerDescriptorSet

    init(current: URL, updates: URL, transaction: URL, staging: URL) throws {
        let urls = [current, updates, transaction, staging]
        var opened: [Int32] = []
        do {
            for url in urls {
                let descriptor = url.path.withCString {
                    open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
                guard descriptor >= 0 else { throw D5InjectedCleanupFailure() }
                opened.append(descriptor)
            }
            values = D5UpdateInstallerDescriptorSet(
                current: opened[0],
                updates: opened[1],
                transaction: opened[2],
                staging: opened[3]
            )
        } catch {
            opened.forEach { Darwin.close($0) }
            throw error
        }
    }

    func close() {
        [values.current, values.updates, values.transaction, values.staging].forEach {
            Darwin.close($0)
        }
    }
}

private final class D5OneShotCleanupFault: @unchecked Sendable {
    private let lock = NSLock()
    private var thrown = false

    var observe: @Sendable (D5EvidenceProcessCleanupEvent) throws -> Void {
        { [self] event in
            guard case .beforeGroupSignal = event else { return }
            let shouldThrow = lock.withLock { () -> Bool in
                guard !thrown else { return false }
                thrown = true
                return true
            }
            if shouldThrow { throw D5InjectedCleanupFailure() }
        }
    }
}

private final class D5OneShotReapFault: @unchecked Sendable {
    private let lock = NSLock()
    private var thrown = false

    var observe: @Sendable (D5EvidenceProcessCleanupEvent) throws -> Void {
        { [self] event in
            guard case .beforeLeaderReap = event else { return }
            let shouldThrow = lock.withLock { () -> Bool in
                guard !thrown else { return false }
                thrown = true
                return true
            }
            if shouldThrow { throw D5InjectedCleanupFailure() }
        }
    }
}

private final class D5TargetedCleanupFault: @unchecked Sendable {
    enum Mode { case groupSignal, leaderReap }

    private let lock = NSLock()
    private let mode: Mode
    private var targetPID: Int32?
    private var thrown = false

    init(mode: Mode) { self.mode = mode }

    func target(_ pid: Int32) {
        lock.withLock { targetPID = pid }
    }

    var observe: @Sendable (D5EvidenceProcessCleanupEvent) throws -> Void {
        { [self] event in
            let observedPID: Int32?
            switch (mode, event) {
            case (.groupSignal, .beforeGroupSignal(_, let leaderPID)):
                observedPID = leaderPID
            case (.leaderReap, .beforeLeaderReap(let leaderPID)):
                observedPID = leaderPID
            default:
                observedPID = nil
            }
            let shouldThrow = lock.withLock { () -> Bool in
                guard !thrown, let targetPID, observedPID == targetPID else { return false }
                thrown = true
                return true
            }
            if shouldThrow { throw D5InjectedCleanupFailure() }
        }
    }
}

private final class D5SwitchableReapFault: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = true

    func disable() { lock.withLock { enabled = false } }

    var observe: @Sendable (D5EvidenceProcessCleanupEvent) throws -> Void {
        { [self] event in
            guard case .beforeLeaderReap = event else { return }
            if lock.withLock({ enabled }) { throw D5InjectedCleanupFailure() }
        }
    }
}

private final class D5FailAfterFirstLiveIdentityLookup: @unchecked Sendable {
    private let lock = NSLock()
    private var returnedLiveIdentity = false

    var lookup: @Sendable (Int32) -> UpdateProcessIdentity? {
        { [self] pid in
            lock.withLock {
                guard !returnedLiveIdentity,
                      let identity = UpdateProcessIdentity.lookup(pid: pid) else { return nil }
                returnedLiveIdentity = true
                return identity
            }
        }
    }
}

private final class D5LeaderWaitableObservation: @unchecked Sendable {
    private let lock = NSLock()
    private var observed = false

    var sawWaitableLeader: Bool { lock.withLock { observed } }

    var observe: @Sendable (D5EvidenceProcessCleanupEvent) throws -> Void {
        { [self] event in
            guard case .beforeGroupSignal(_, let leaderPID) = event else { return }
            var info = siginfo_t()
            guard waitid(
                P_PID,
                id_t(bitPattern: leaderPID),
                &info,
                WEXITED | WNOHANG | WNOWAIT
            ) == 0,
            info.si_pid == leaderPID else {
                throw D5InjectedCleanupFailure()
            }
            lock.withLock { observed = true }
        }
    }
}

private struct D5HarnessFixture {
    let allowedRoot: URL
    let runRoot: URL
    let outputURL: URL
    let startGateURL: URL
    let continueGateURL: URL
    let configuration: D5EvidenceConfiguration

    static func make(
        scenario: D5EvidenceConfiguration.Scenario = .dualInstance,
        role: D5EvidenceConfiguration.Role = .owner,
        outputName: String = "result.json"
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
        let outputURL = outputDirectory.appendingPathComponent(outputName)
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

    func configuration(
        role: D5EvidenceConfiguration.Role,
        outputName: String
    ) throws -> D5EvidenceConfiguration {
        var environment = [
            "NUSTO_D5_EVIDENCE_MODE": "1",
            "NUSTO_D5_EVIDENCE_RUN_ID": configuration.runID.uuidString,
            "NUSTO_D5_EVIDENCE_ROOT": runRoot.path,
            "NUSTO_D5_EVIDENCE_SCENARIO": configuration.scenario.rawValue,
            "NUSTO_D5_EVIDENCE_ROLE": role.rawValue,
            "NUSTO_D5_EVIDENCE_OUTPUT": outputURL.deletingLastPathComponent().appendingPathComponent(outputName).path,
            "NUSTO_D5_EVIDENCE_START_GATE": startGateURL.path,
            "NUSTO_D5_EVIDENCE_CONTINUE_GATE": continueGateURL.path,
        ]
        return try XCTUnwrap(D5EvidenceConfiguration.resolve(
            environment: environment,
            bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
            allowedRoot: allowedRoot
        ))
    }

    func result(
        status: D5EvidenceResult.Status = .stagedFailure,
        transactionID: UUID? = nil,
        appProcessIdentity: UpdateProcessIdentity = .init(pid: 991, startSeconds: 123, startMicroseconds: 456),
        targetProcessIdentity: UpdateProcessIdentity? = nil,
        helperProcessIdentity: UpdateProcessIdentity? = nil,
        helperExitStatus: Int32? = nil,
        brokerProcessIdentity: UpdateProcessIdentity? = nil,
        brokerExitStatus: Int32? = nil,
        observedPhase: UpdateTransactionPhase? = nil,
        transactionCount: Int? = nil,
        finalizedObjects: Int? = nil,
        disposition: D5EvidenceResult.Disposition? = nil,
        acceptedNames: [String]? = nil,
        preservedNames: [String]? = nil,
        legacyMarkerIdentity: UpdateFilesystemIdentity? = nil,
        ambiguousDeletionCount: Int? = nil,
        sentinels: [String: String] = [:],
        residuals: D5EvidenceResult.ResidualInventory = .init([:]),
        isolation: D5EvidenceResult.IsolationAssertions = .isolatedDefaults,
        error: String? = "scenario role staged: dualInstance/owner"
    ) -> D5EvidenceResult {
        D5EvidenceResult(
            configuration: configuration,
            app: .init(
                bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
                executablePath: runRoot.appendingPathComponent("Nusto.app/Contents/MacOS/Nusto").path,
                processIdentity: appProcessIdentity
            ),
            status: status,
            transactionID: transactionID,
            targetProcessIdentity: targetProcessIdentity,
            helperProcessIdentity: helperProcessIdentity,
            helperExitStatus: helperExitStatus,
            brokerProcessIdentity: brokerProcessIdentity,
            brokerExitStatus: brokerExitStatus,
            observedPhase: observedPhase,
            transactionCount: transactionCount,
            finalizedObjects: finalizedObjects,
            disposition: disposition,
            acceptedNames: acceptedNames,
            preservedNames: preservedNames,
            legacyMarkerIdentity: legacyMarkerIdentity,
            ambiguousDeletionCount: ambiguousDeletionCount,
            sentinelSHA256: sentinels,
            residuals: residuals,
            isolation: isolation,
            error: error
        )
    }

    func actualAppIdentity() throws -> D5EvidenceResult.AppIdentity {
        .init(
            bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
            executablePath: runRoot.appendingPathComponent("Nusto.app/Contents/MacOS/Nusto").path,
            processIdentity: try XCTUnwrap(UpdateProcessIdentity.current())
        )
    }

    func completedLegacyResult(acceptedNames: [String]) -> D5EvidenceResult {
        result(
            status: .success,
            finalizedObjects: acceptedNames.count,
            disposition: .swept,
            acceptedNames: acceptedNames,
            preservedNames: ["Downloads/nested"],
            legacyMarkerIdentity: .init(device: 12, inode: 34),
            ambiguousDeletionCount: 0,
            sentinels: ["Downloads/nested": String(repeating: "a", count: 64)],
            error: nil
        )
    }

    func completedInstallResult() -> D5EvidenceResult {
        let residuals = Dictionary(
            uniqueKeysWithValues: D5EvidenceResult.ResidualClass.allCases.map {
                ($0, D5EvidenceResult.ResidualMeasurement(count: 0, bytes: 0))
            }
        )
        return result(
            status: .success,
            transactionID: UUID(),
            targetProcessIdentity: .init(pid: 992, startSeconds: 124, startMicroseconds: 457),
            helperProcessIdentity: .init(pid: 993, startSeconds: 125, startMicroseconds: 458),
            helperExitStatus: 0,
            brokerProcessIdentity: .init(pid: 994, startSeconds: 126, startMicroseconds: 459),
            brokerExitStatus: 0,
            observedPhase: .installing,
            transactionCount: 1,
            finalizedObjects: 0,
            disposition: .installed,
            residuals: .init(residuals),
            isolation: .init(
                rootValidated: true,
                bundleIdentifierValidated: true,
                updatesRootIsolated: true,
                defaultUpdatesResolverUnused: true,
                applicationsDirectoryUntouched: true,
                userApplicationSupportUntouched: true,
                currentAppBelowRunRoot: true,
                stagedAppBelowRunRoot: true,
                relaunchExecutableInjected: true
            ),
            error: nil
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

    static func directory(_ url: URL, file: String, byteCount: Int) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let fileURL = url.appendingPathComponent(file)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(repeating: 1, count: byteCount).write(to: fileURL)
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

private struct D5LegacyMatrix {
    let acceptedNames: [String]
    let preservedNames: [String]
    let preservedDigests: [String: String]

    static func seed(in updatesRoot: URL, now: Date) throws -> Self {
        let downloads = updatesRoot.appendingPathComponent("Downloads", isDirectory: true)
        let staging = updatesRoot.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)

        let acceptedDownloadName = "A9913505-DCD1-47CE-A70A-D6A92D96E913"
        let acceptedDownload = downloads.appendingPathComponent(acceptedDownloadName, isDirectory: true)
        let acceptedVersion = staging.appendingPathComponent("2.3.4", isDirectory: true)
        let acceptedScript = staging.appendingPathComponent("install-2.3.4.zsh")
        try directory(acceptedDownload, file: "payload.bin", contents: "accepted download")
        try directory(acceptedVersion, file: "Nusto.app/Contents/payload.bin", contents: "accepted staging")
        try Data("#!/bin/zsh\n".utf8).write(to: acceptedScript)

        let youngDownload = downloads.appendingPathComponent(
            "B9913505-DCD1-47CE-A70A-D6A92D96E913",
            isDirectory: true
        )
        let boundaryDownload = downloads.appendingPathComponent(
            "C9913505-DCD1-47CE-A70A-D6A92D96E913",
            isDirectory: true
        )
        let malformedDownload = downloads.appendingPathComponent(
            "d9913505-dcd1-47ce-a70a-d6a92d96e913",
            isDirectory: true
        )
        let nestedDownload = downloads.appendingPathComponent("nested", isDirectory: true)
        let nestedValidDownload = nestedDownload.appendingPathComponent(
            "D9913505-DCD1-47CE-A70A-D6A92D96E913",
            isDirectory: true
        )
        let wrongKindDownload = downloads.appendingPathComponent(
            "E9913505-DCD1-47CE-A70A-D6A92D96E913"
        )
        let symlinkDownload = downloads.appendingPathComponent(
            "F9913505-DCD1-47CE-A70A-D6A92D96E913"
        )
        try directory(youngDownload, file: "payload.bin", contents: "young")
        try directory(boundaryDownload, file: "payload.bin", contents: "boundary")
        try directory(malformedDownload, file: "payload.bin", contents: "malformed")
        try directory(nestedValidDownload, file: "payload.bin", contents: "nested")
        try Data("wrong kind".utf8).write(to: wrongKindDownload)
        try FileManager.default.createSymbolicLink(at: symlinkDownload, withDestinationURL: malformedDownload)

        let youngVersion = staging.appendingPathComponent("3.4.5", isDirectory: true)
        let boundaryVersion = staging.appendingPathComponent("4.5.6", isDirectory: true)
        let malformedVersion = staging.appendingPathComponent("release-latest", isDirectory: true)
        let unicodeNumeric = staging.appendingPathComponent("٢.٣.٤", isDirectory: true)
        let nestedStaging = staging.appendingPathComponent("nested", isDirectory: true)
        let nestedValidVersion = nestedStaging.appendingPathComponent("6.7.8", isDirectory: true)
        let symlinkVersion = staging.appendingPathComponent("7.8.9")
        let wrongKindVersion = staging.appendingPathComponent("8.9.0")
        let wrongKindScript = staging.appendingPathComponent("install-9.10.11.zsh", isDirectory: true)
        let unsafeScript = staging.appendingPathComponent("install-release.zsh")
        let unsafeVersion = staging.appendingPathComponent("1..2", isDirectory: true)
        try directory(youngVersion, file: "payload.bin", contents: "young version")
        try directory(boundaryVersion, file: "payload.bin", contents: "boundary version")
        try directory(malformedVersion, file: "payload.bin", contents: "malformed version")
        try directory(unicodeNumeric, file: "payload.bin", contents: "unicode numeric")
        try directory(nestedValidVersion, file: "payload.bin", contents: "nested version")
        try FileManager.default.createSymbolicLink(at: symlinkVersion, withDestinationURL: malformedVersion)
        try Data("wrong version kind".utf8).write(to: wrongKindVersion)
        try FileManager.default.createDirectory(at: wrongKindScript, withIntermediateDirectories: false)
        try Data("unsafe script".utf8).write(to: unsafeScript)
        try FileManager.default.createDirectory(at: unsafeVersion, withIntermediateDirectories: false)

        let old = now.addingTimeInterval(-86_401)
        let boundary = now.addingTimeInterval(-86_400)
        for url in [acceptedDownload, acceptedVersion, acceptedScript,
                    malformedDownload, nestedDownload, nestedValidDownload, wrongKindDownload,
                    malformedVersion, unicodeNumeric, nestedStaging, nestedValidVersion,
                    wrongKindVersion, wrongKindScript, unsafeScript, unsafeVersion] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        try FileManager.default.setAttributes([.modificationDate: boundary], ofItemAtPath: boundaryDownload.path)
        try FileManager.default.setAttributes([.modificationDate: boundary], ofItemAtPath: boundaryVersion.path)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-1)],
            ofItemAtPath: youngDownload.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-1)],
            ofItemAtPath: youngVersion.path
        )

        let acceptedNames = [
                "Downloads/\(acceptedDownloadName)",
                "Staging/2.3.4",
                "Staging/install-2.3.4.zsh",
            ]
        let preservedNames = [
                "Downloads/B9913505-DCD1-47CE-A70A-D6A92D96E913",
                "Downloads/C9913505-DCD1-47CE-A70A-D6A92D96E913",
                "Downloads/E9913505-DCD1-47CE-A70A-D6A92D96E913",
                "Downloads/F9913505-DCD1-47CE-A70A-D6A92D96E913",
                "Downloads/d9913505-dcd1-47ce-a70a-d6a92d96e913",
                "Downloads/nested",
                "Staging/1..2",
                "Staging/3.4.5",
                "Staging/4.5.6",
                "Staging/7.8.9",
                "Staging/8.9.0",
                "Staging/install-9.10.11.zsh",
                "Staging/install-release.zsh",
                "Staging/nested",
                "Staging/release-latest",
                "Staging/٢.٣.٤",
            ].sorted()
        return Self(
            acceptedNames: acceptedNames,
            preservedNames: preservedNames,
            preservedDigests: try Dictionary(uniqueKeysWithValues: preservedNames.map {
                ($0, try D5IndependentLegacyDigest.digest(
                    updatesRoot.appendingPathComponent($0)
                ))
            })
        )
    }

    static func entryExists(_ relativeName: String, below root: URL) -> Bool {
        var metadata = stat()
        return relativeName.withCString { relative in
            let descriptor = root.path.withCString {
                open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard descriptor >= 0 else { return false }
            defer { close(descriptor) }
            return fstatat(descriptor, relative, &metadata, AT_SYMLINK_NOFOLLOW) == 0
        }
    }

    private static func directory(_ url: URL, file: String, contents: String) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let fileURL = url.appendingPathComponent(file)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(contents.utf8).write(to: fileURL)
    }
}

private enum D5IndependentLegacyDigest {
    private struct Child: Codable {
        let name: String
        let kind: String
        let digest: String
    }

    static func digest(_ url: URL) throws -> String {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0 else { throw POSIXError(.ENOENT) }
        switch metadata.st_mode & mode_t(S_IFMT) {
        case mode_t(S_IFREG):
            return sha256(try Data(contentsOf: url, options: [.mappedIfSafe]))
        case mode_t(S_IFLNK):
            return sha256(Data(try FileManager.default.destinationOfSymbolicLink(
                atPath: url.path
            ).utf8))
        case mode_t(S_IFDIR):
            let names = try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
            let children = try names.map { name -> Child in
                let childURL = url.appendingPathComponent(name)
                var childMetadata = stat()
                guard lstat(childURL.path, &childMetadata) == 0 else {
                    throw POSIXError(.ENOENT)
                }
                let kind: String
                switch childMetadata.st_mode & mode_t(S_IFMT) {
                case mode_t(S_IFREG): kind = "regular"
                case mode_t(S_IFDIR): kind = "directory"
                case mode_t(S_IFLNK): kind = "symbolicLink"
                default: throw POSIXError(.EINVAL)
                }
                return Child(name: name, kind: kind, digest: try digest(childURL))
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return sha256(try encoder.encode(children))
        default:
            throw POSIXError(.EINVAL)
        }
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private final class D5SleepProcess {
    let process: Process
    let pid: Int32

    var identity: UpdateProcessIdentity? {
        for _ in 0..<100 {
            if let identity = UpdateProcessIdentity.lookup(pid: pid) { return identity }
            usleep(10_000)
        }
        return nil
    }

    private init(process: Process) {
        self.process = process
        pid = process.processIdentifier
    }

    static func spawn() throws -> D5SleepProcess {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["60"]
        try process.run()
        return D5SleepProcess(process: process)
    }

    func killAndReap() {
        if process.isRunning { _ = Darwin.kill(pid, SIGKILL) }
        process.waitUntilExit()
    }
}

private func withPreservedD5Descriptors<T>(
    _ descriptors: [Int32],
    _ body: () throws -> T
) throws -> T {
    let preserved = descriptors.map { descriptor -> (Int32, Int32, Int32) in
        let flags = fcntl(descriptor, F_GETFD)
        let backup = flags >= 0 ? fcntl(descriptor, F_DUPFD_CLOEXEC, 768) : -1
        close(descriptor)
        return (descriptor, backup, flags)
    }
    defer {
        for (descriptor, backup, flags) in preserved.reversed() {
            close(descriptor)
            if backup >= 0 {
                _ = dup2(backup, descriptor)
                _ = fcntl(descriptor, F_SETFD, flags)
                close(backup)
            }
        }
    }
    return try body()
}
#endif
