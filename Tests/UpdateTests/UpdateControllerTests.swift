import XCTest
@testable import Nusto

@MainActor
final class UpdateControllerTests: XCTestCase {
    func testIgnoresSameOrOlderVersion() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(version: "0.1.0"))
        XCTAssertEqual(controller.state, .idle)

        await controller.processHeartbeatUpdate(.fixture(version: "0.0.9"))
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(environment.downloaderSpy.downloadURLs, [])
    }

    func testRejectsNonHTTPSDownloadURL() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(downloadUrl: "http://example.test/nusto.zip"))

        XCTAssertEqual(controller.state, .failed(.invalidDownloadURL))
        XCTAssertEqual(environment.downloaderSpy.downloadURLs, [])
    }

    func testRejectsDownloadURLWithoutHost() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(downloadUrl: "https:/nusto.zip"))

        XCTAssertEqual(controller.state, .failed(.invalidDownloadURL))
        XCTAssertEqual(environment.downloaderSpy.downloadURLs, [])
    }

    func testRejectsMissingVersion() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(version: nil))

        XCTAssertEqual(controller.state, .failed(.missingVersion))
        XCTAssertEqual(environment.downloaderSpy.downloadURLs, [])
    }

    func testRejectsInvalidVersionBeforeDownloading() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(version: "1.2/../../escape"))

        XCTAssertEqual(controller.state, .failed(.invalidVersion))
        XCTAssertEqual(environment.downloaderSpy.downloadURLs, [])
        XCTAssertEqual(environment.extractorSpy.calls, [])
    }

    func testRejectsMissingSHA256() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(sha256: " "))

        XCTAssertEqual(controller.state, .failed(.missingSHA256))
        XCTAssertEqual(environment.downloaderSpy.downloadURLs, [])
    }

    func testRejectsSHA256Mismatch() async {
        let environment = FakeUpdateEnvironment()
        environment.hasherSpy.hash = "different"
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(sha256: "ABC123"))

        XCTAssertEqual(controller.state, .failed(.sha256Mismatch))
    }

    func testRejectsBundleIDMismatch() async {
        let environment = FakeUpdateEnvironment()
        environment.bundleVerifierSpy.error = UpdateFailure.bundleIDMismatch
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(controller.state, .failed(.bundleIDMismatch))
    }

    func testRejectsSignatureMismatch() async {
        let environment = FakeUpdateEnvironment()
        environment.signatureVerifierSpy.error = UpdateFailure.signatureMismatch
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(controller.state, .failed(.signatureMismatch))
    }

    func testEntersReadyStateAfterAllValidationPasses() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            sha256: "ABC123",
            mandatory: true,
            minSupportedVersion: "0.1.0",
            notes: "Update notes",
            publishedAt: "2026-05-05T00:00:00Z"
        ))

        XCTAssertEqual(environment.downloaderSpy.downloadURLs, [URL(string: "https://downloads.example.test/nusto-0.2.0.zip")!])
        XCTAssertEqual(environment.hasherSpy.fileURLs, [environment.downloadedZipURL])
        XCTAssertEqual(environment.extractorSpy.calls, [
            FakeArchiveExtractor.Call(zipURL: environment.downloadedZipURL, version: "0.2.0")
        ])
        XCTAssertEqual(environment.bundleVerifierSpy.calls, [
            FakeBundleVerifier.Call(
                appURL: environment.stagedAppURL,
                expectedBundleID: "ai.nusto.Nusto",
                targetVersion: "0.2.0",
                currentVersion: "0.1.0"
            )
        ])
        XCTAssertEqual(environment.signatureVerifierSpy.calls, [
            FakeSignatureVerifier.Call(
                appURL: environment.stagedAppURL,
                requirement: UpdateSigningRequirement(teamID: "TEAM123", commonName: "Developer ID Application: Nusto")
            )
        ])
        XCTAssertEqual(environment.installerSpy.readyUpdates, [])
        XCTAssertEqual(controller.state, .readyToInstall(UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: "Update notes",
            mandatory: true,
            minSupportedVersion: "0.1.0",
            stagedAppURL: environment.stagedAppURL,
            publishedAt: "2026-05-05T00:00:00Z"
        )))
    }

    func testRetriesSameVersionAfterFailedDownload() async {
        let environment = FakeUpdateEnvironment()
        environment.downloaderSpy.error = TestError("network down")
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(version: "0.2.0"))
        XCTAssertEqual(controller.state, .failed(.downloadFailed("network down")))

        environment.downloaderSpy.error = nil
        await controller.processHeartbeatUpdate(.fixture(version: "0.2.0"))

        XCTAssertEqual(environment.downloaderSpy.downloadURLs.count, 2)
        XCTAssertEqual(controller.state, .readyToInstall(UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )))
    }

    func testIgnoresDuplicateInFlightVersion() async {
        let environment = FakeUpdateEnvironment()
        environment.downloaderSpy.suspendsDownloads = true
        let controller = UpdateController(environment: environment)

        let firstTask = Task {
            await controller.processHeartbeatUpdate(.fixture(version: "0.2.0"))
        }
        await waitUntil { environment.downloaderSpy.pendingVersions == ["0.2.0"] }

        let duplicateTask = Task {
            await controller.processHeartbeatUpdate(.fixture(version: "0.2.0"))
        }
        await duplicateTask.value

        XCTAssertEqual(environment.downloaderSpy.downloadURLs.count, 1)

        environment.downloaderSpy.resume(version: "0.2.0", with: environment.downloadedZipURL)
        await firstTask.value
    }

    func testMapsGenericExtractionErrorToExtractionFailed() async {
        let environment = FakeUpdateEnvironment()
        environment.extractorSpy.error = TestError("bad zip")
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(controller.state, .failed(.extractionFailed("bad zip")))
    }

    func testMapsGenericBundleVerifierErrorToInvalidBundle() async {
        let environment = FakeUpdateEnvironment()
        environment.bundleVerifierSpy.error = TestError("missing plist")
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(controller.state, .failed(.invalidBundle))
    }

    func testRejectsBundleTargetVersionMismatchWithoutReadyState() async {
        let environment = FakeUpdateEnvironment()
        environment.bundleVerifierSpy.error = UpdateFailure.bundleVersionMismatch
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(version: "0.2.0"))

        XCTAssertEqual(controller.state, .failed(.bundleVersionMismatch))
        XCTAssertEqual(environment.installerSpy.readyUpdates, [])
    }

    func testMapsGenericSignatureVerifierErrorToSignatureMismatch() async {
        let environment = FakeUpdateEnvironment()
        environment.signatureVerifierSpy.error = TestError("not signed")
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(controller.state, .failed(.signatureMismatch))
    }

    func testOlderSlowUpdateDoesNotOverwriteNewerReadyState() async {
        let environment = FakeUpdateEnvironment()
        environment.downloaderSpy.suspendsDownloads = true
        let controller = UpdateController(environment: environment)

        let olderTask = Task {
            await controller.processHeartbeatUpdate(.fixture(
                version: "0.2.0",
                downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip"
            ))
        }
        await waitUntil { environment.downloaderSpy.pendingVersions == ["0.2.0"] }

        let newerTask = Task {
            await controller.processHeartbeatUpdate(.fixture(
                version: "0.3.0",
                downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip"
            ))
        }
        await waitUntil { Set(environment.downloaderSpy.pendingVersions) == Set(["0.2.0", "0.3.0"]) }

        environment.downloaderSpy.resume(version: "0.3.0", with: environment.downloadedZipURL)
        await newerTask.value
        XCTAssertEqual(controller.state, .readyToInstall(UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.3.0",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )))

        environment.downloaderSpy.resume(version: "0.2.0", with: environment.downloadedZipURL)
        await olderTask.value

        XCTAssertEqual(controller.state, .readyToInstall(UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.3.0",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )))
    }

    func testLowerVersionCanBecomeReadyAfterHigherCandidateFails() async {
        let environment = FakeUpdateEnvironment()
        environment.downloaderSpy.failuresByVersion["0.3.0"] = TestError("network down")
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.3.0",
            downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip"
        ))
        XCTAssertEqual(controller.state, .failed(.downloadFailed("network down")))

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip"
        ))

        XCTAssertEqual(controller.state, .readyToInstall(UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )))
    }

    func testOlderInFlightCanBecomeReadyAfterNewerCandidateFails() async {
        let environment = FakeUpdateEnvironment()
        environment.downloaderSpy.suspendsDownloads = true
        environment.downloaderSpy.failuresByVersion["0.3.0"] = TestError("network down")
        let controller = UpdateController(environment: environment)

        let olderTask = Task {
            await controller.processHeartbeatUpdate(.fixture(
                version: "0.2.0",
                downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip"
            ))
        }
        await waitUntil { environment.downloaderSpy.pendingVersions == ["0.2.0"] }

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.3.0",
            downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip"
        ))
        XCTAssertEqual(controller.state, .failed(.downloadFailed("network down")))

        environment.downloaderSpy.resume(version: "0.2.0", with: environment.downloadedZipURL)
        await olderTask.value

        XCTAssertEqual(controller.state, .readyToInstall(UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )))
    }

    func testDeferredValidatedOlderUpdateBecomesReadyAfterNewerCandidateFails() async {
        let environment = FakeUpdateEnvironment()
        environment.downloaderSpy.suspendsDownloads = true
        let controller = UpdateController(environment: environment)

        let olderTask = Task {
            await controller.processHeartbeatUpdate(.fixture(
                version: "0.2.0",
                downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip"
            ))
        }
        await waitUntil { environment.downloaderSpy.pendingVersions == ["0.2.0"] }

        let newerTask = Task {
            await controller.processHeartbeatUpdate(.fixture(
                version: "0.3.0",
                downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip"
            ))
        }
        await waitUntil { Set(environment.downloaderSpy.pendingVersions) == Set(["0.2.0", "0.3.0"]) }

        environment.downloaderSpy.resume(version: "0.2.0", with: environment.downloadedZipURL)
        await olderTask.value
        XCTAssertEqual(controller.state, .downloading(version: "0.3.0"))

        environment.downloaderSpy.resume(version: "0.3.0", throwing: TestError("network down"))
        await newerTask.value

        XCTAssertEqual(controller.state, .readyToInstall(UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )))
    }

    func testVisibleReadyUpdateIsRestoredWhenNewerCandidateFails() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip",
            notes: "Ready 0.2"
        ))
        let ready = UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: "Ready 0.2",
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )
        XCTAssertEqual(controller.state, .readyToInstall(ready))

        environment.downloaderSpy.suspendsDownloads = true
        let newerTask = Task {
            await controller.processHeartbeatUpdate(.fixture(
                version: "0.3.0",
                downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip"
            ))
        }
        await waitUntil { environment.downloaderSpy.pendingVersions == ["0.3.0"] }
        XCTAssertEqual(controller.state, .downloading(version: "0.3.0"))

        environment.downloaderSpy.resume(version: "0.3.0", throwing: TestError("network down"))
        await newerTask.value

        XCTAssertEqual(controller.state, .readyToInstall(ready))

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip"
        ))
        XCTAssertEqual(environment.downloaderSpy.downloadURLs.count, 2)
        XCTAssertEqual(controller.state, .readyToInstall(ready))
    }

    func testVisibleReadyUpdateRemainsVisibleWhenHeartbeatOmitsVersion() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip",
            notes: "Ready 0.2"
        ))
        let ready = UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: "Ready 0.2",
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )
        XCTAssertEqual(controller.state, .readyToInstall(ready))

        await controller.processHeartbeatUpdate(.fixture(version: nil))
        XCTAssertEqual(controller.state, .readyToInstall(ready))

        await controller.processHeartbeatUpdate(.fixture(version: " "))
        XCTAssertEqual(controller.state, .readyToInstall(ready))
    }

    func testInstallFailureRestoresReadyUpdateAndRecordsAttempt() async {
        let environment = FakeUpdateEnvironment()
        environment.installerSpy.error = TestError("permission denied")
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip",
            notes: "Ready 0.2"
        ))
        let ready = UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: "Ready 0.2",
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )
        XCTAssertEqual(controller.state, .readyToInstall(ready))

        controller.installReadyUpdate()

        XCTAssertEqual(environment.installerSpy.readyUpdates, [ready])
        XCTAssertEqual(controller.state, .readyToInstall(ready))
    }

    func testMissingStagedAppInstallFailureClearsReadyAndAllowsRedownload() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip",
            notes: "Ready 0.2"
        ))
        let ready = UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: "Ready 0.2",
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )
        XCTAssertEqual(controller.state, .readyToInstall(ready))

        environment.installerSpy.error = UpdateInstallerError.missingStagedApp(environment.stagedAppURL)
        controller.installReadyUpdate()

        XCTAssertEqual(environment.installerSpy.readyUpdates, [ready])
        guard case .failed(.installFailed) = controller.state else {
            return XCTFail("Expected missing staged app to fail instead of restoring ready state, got \(controller.state)")
        }

        environment.installerSpy.error = nil
        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip",
            notes: "Ready 0.2"
        ))

        XCTAssertEqual(environment.downloaderSpy.downloadURLs.count, 2)
        XCTAssertEqual(controller.state, .readyToInstall(ready))
    }
}

private extension HeartbeatUpdateInfo {
    static func fixture(
        version: String? = "0.2.0",
        downloadUrl: String? = "https://downloads.example.test/nusto-0.2.0.zip",
        sha256: String? = "ABC123",
        mandatory: Bool = false,
        minSupportedVersion: String? = nil,
        notes: String? = nil,
        publishedAt: String? = nil
    ) -> HeartbeatUpdateInfo {
        HeartbeatUpdateInfo(
            version: version,
            downloadUrl: downloadUrl,
            sha256: sha256,
            mandatory: mandatory,
            minSupportedVersion: minSupportedVersion,
            notes: notes,
            publishedAt: publishedAt
        )
    }
}

private final class FakeUpdateEnvironment: UpdateControllerEnvironment {
    var currentVersion = "0.1.0"
    var expectedBundleID = "ai.nusto.Nusto"
    var signingRequirement = UpdateSigningRequirement(
        teamID: "TEAM123",
        commonName: "Developer ID Application: Nusto"
    )

    let downloadedZipURL = URL(fileURLWithPath: "/tmp/nusto-update.zip")
    let stagedAppURL = URL(fileURLWithPath: "/tmp/Nusto.app")

    let downloaderSpy = FakeDownloader()
    let hasherSpy = FakeHasher()
    let extractorSpy = FakeArchiveExtractor()
    let bundleVerifierSpy = FakeBundleVerifier()
    let signatureVerifierSpy = FakeSignatureVerifier()
    let installerSpy = FakeInstaller()

    var downloader: UpdateDownloading { downloaderSpy }
    var hasher: UpdateHashing { hasherSpy }
    var extractor: UpdateArchiveExtracting { extractorSpy }
    var bundleVerifier: UpdateBundleVerifying { bundleVerifierSpy }
    var signatureVerifier: UpdateSignatureVerifying { signatureVerifierSpy }
    var installer: UpdateInstalling { installerSpy }

    init() {
        downloaderSpy.resultURL = downloadedZipURL
        hasherSpy.hash = "ABC123"
        extractorSpy.resultURL = stagedAppURL
    }
}

private final class FakeDownloader: UpdateDownloading {
    private(set) var downloadURLs: [URL] = []
    private(set) var pendingVersions: [String] = []
    private var continuations: [String: CheckedContinuation<URL, Error>] = [:]
    var resultURL = URL(fileURLWithPath: "/tmp/download.zip")
    var error: Error?
    var failuresByVersion: [String: Error] = [:]
    var suspendsDownloads = false

    func download(from url: URL) async throws -> URL {
        downloadURLs.append(url)
        let version = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "nusto-", with: "")
        if let versionError = failuresByVersion[version] {
            throw versionError
        }
        if let error {
            throw error
        }
        if suspendsDownloads {
            pendingVersions.append(version)
            return try await withCheckedThrowingContinuation { continuation in
                continuations[version] = continuation
            }
        }
        return resultURL
    }

    func resume(version: String, with url: URL) {
        pendingVersions.removeAll { $0 == version }
        continuations.removeValue(forKey: version)?.resume(returning: url)
    }

    func resume(version: String, throwing error: Error) {
        pendingVersions.removeAll { $0 == version }
        continuations.removeValue(forKey: version)?.resume(throwing: error)
    }
}

private final class FakeHasher: UpdateHashing {
    private(set) var fileURLs: [URL] = []
    var hash = "ABC123"
    var error: Error?

    func sha256Hex(of fileURL: URL) throws -> String {
        fileURLs.append(fileURL)
        if let error {
            throw error
        }
        return hash
    }
}

private final class FakeArchiveExtractor: UpdateArchiveExtracting {
    struct Call: Equatable {
        let zipURL: URL
        let version: String
    }

    private(set) var calls: [Call] = []
    var resultURL = URL(fileURLWithPath: "/tmp/Nusto.app")
    var error: Error?

    func extractApp(from zipURL: URL, version: String) throws -> URL {
        calls.append(Call(zipURL: zipURL, version: version))
        if let error {
            throw error
        }
        return resultURL
    }
}

private final class FakeBundleVerifier: UpdateBundleVerifying {
    struct Call: Equatable {
        let appURL: URL
        let expectedBundleID: String
        let targetVersion: String
        let currentVersion: String
    }

    private(set) var calls: [Call] = []
    var error: Error?

    func verifyBundle(
        at appURL: URL,
        expectedBundleID: String,
        targetVersion: String,
        currentVersion: String
    ) throws {
        calls.append(Call(
            appURL: appURL,
            expectedBundleID: expectedBundleID,
            targetVersion: targetVersion,
            currentVersion: currentVersion
        ))
        if let error {
            throw error
        }
    }
}

private final class FakeSignatureVerifier: UpdateSignatureVerifying {
    struct Call: Equatable {
        let appURL: URL
        let requirement: UpdateSigningRequirement
    }

    private(set) var calls: [Call] = []
    var error: Error?

    func verifySignature(at appURL: URL, requirement: UpdateSigningRequirement) throws {
        calls.append(Call(appURL: appURL, requirement: requirement))
        if let error {
            throw error
        }
    }
}

private final class FakeInstaller: UpdateInstalling {
    private(set) var readyUpdates: [UpdateReady] = []
    var error: Error?

    func installAndRelaunch(ready: UpdateReady) throws {
        readyUpdates.append(ready)
        if let error {
            throw error
        }
    }
}

private struct TestError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? {
        message
    }
}

private func waitUntil(
    timeoutNanoseconds: UInt64 = 1_000_000_000,
    condition: @escaping @MainActor () -> Bool
) async {
    let start = ContinuousClock.now
    while !(await condition()) {
        if start.duration(to: .now) > .nanoseconds(Int64(timeoutNanoseconds)) {
            return
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}
