import CryptoKit
import Darwin
import XCTest
@testable import Nusto

final class UpdateDownloadAndVerificationTests: XCTestCase {
    func testDefaultDownloaderSessionHasBoundedTimeoutsAndNoCacheReuse() {
        let configuration = URLSessionUpdateDownloader.defaultSessionConfiguration()

        XCTAssertEqual(configuration.timeoutIntervalForRequest, 60)
        XCTAssertEqual(
            configuration.timeoutIntervalForResource,
            URLSessionUpdateDownloader.resourceTimeout
        )
        XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertFalse(configuration.waitsForConnectivity)
        XCTAssertEqual(URLSessionUpdateDownloader.maximumDownloadBytes, 512 * 1024 * 1024)
    }

    @MainActor
    func testDownloaderWritesOnlyToExplicitDestination() async throws {
        let dir = try makeTempDirectory()
        let destination = dir.appendingPathComponent("owned/update.zip")
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: false
        )
        StubUpdateURLProtocol.responseData = Data("archive".utf8)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubUpdateURLProtocol.self]
        let downloader = URLSessionUpdateDownloader(
            session: URLSession(configuration: configuration)
        )

        try await downloader.download(
            from: URL(string: "https://downloads.example.test/update.zip")!,
            to: destination
        )

        XCTAssertEqual(try Data(contentsOf: destination), Data("archive".utf8))
    }

    @MainActor
    func testDownloaderDoesNotRecreateMissingOwnedParent() async throws {
        let dir = try makeTempDirectory()
        let ownedParent = dir.appendingPathComponent("missing-owned-root", isDirectory: true)
        let destination = ownedParent.appendingPathComponent("update.zip")
        StubUpdateURLProtocol.responseData = Data("archive".utf8)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubUpdateURLProtocol.self]
        let downloader = URLSessionUpdateDownloader(
            session: URLSession(configuration: configuration)
        )

        do {
            try await downloader.download(
                from: URL(string: "https://downloads.example.test/update.zip")!,
                to: destination
            )
            XCTFail("expected missing owned parent to fail")
        } catch {}

        XCTAssertFalse(FileManager.default.fileExists(atPath: ownedParent.path))
    }

    @MainActor
    func testDownloaderPinsDestinationParentAcrossNetworkAwait() async throws {
        let dir = try makeTempDirectory()
        let parent = dir.appendingPathComponent("transaction", isDirectory: true)
        let displacedParent = dir.appendingPathComponent("displaced-transaction", isDirectory: true)
        let outside = dir.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        let payload = Data("archive-after-await".utf8)
        let requestStarted = expectation(description: "download request started")
        StubUpdateURLProtocol.configureSuspendedResponse(
            data: payload,
            onStart: { requestStarted.fulfill() }
        )
        defer { StubUpdateURLProtocol.reset() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubUpdateURLProtocol.self]
        let downloader = URLSessionUpdateDownloader(
            session: URLSession(configuration: configuration)
        )
        let destination = parent.appendingPathComponent("update.zip")

        let download = Task {
            try await downloader.download(
                from: URL(string: "https://downloads.example.test/update.zip")!,
                to: destination
            )
        }
        await fulfillment(of: [requestStarted], timeout: 2)
        try FileManager.default.moveItem(at: parent, to: displacedParent)
        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: outside)
        StubUpdateURLProtocol.resumeSuspendedResponse()
        try await download.value

        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: outside.appendingPathComponent("update.zip").path
            )
        )
        XCTAssertEqual(
            try Data(contentsOf: displacedParent.appendingPathComponent("update.zip")),
            payload
        )
    }

    @MainActor
    func testDownloaderDoesNotOverwriteExistingDestinationChild() async throws {
        let dir = try makeTempDirectory()
        let parent = dir.appendingPathComponent("transaction", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        let destination = parent.appendingPathComponent("update.zip")
        let existing = Data("keep-existing".utf8)
        try existing.write(to: destination)
        StubUpdateURLProtocol.responseData = Data("replacement".utf8)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubUpdateURLProtocol.self]
        let downloader = URLSessionUpdateDownloader(
            session: URLSession(configuration: configuration)
        )

        do {
            try await downloader.download(
                from: URL(string: "https://downloads.example.test/update.zip")!,
                to: destination
            )
            XCTFail("expected exclusive destination creation to fail")
        } catch {}

        XCTAssertEqual(try Data(contentsOf: destination), existing)
    }

    @MainActor
    func testDownloaderClosesPinnedParentAfterHTTPFailure() async throws {
        let dir = try makeTempDirectory()
        let parent = dir.appendingPathComponent("transaction", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        let baseline = try matchingOpenDescriptorCount(for: parent)
        StubUpdateURLProtocol.configureImmediateResponse(data: Data(), statusCode: 500)
        defer { StubUpdateURLProtocol.reset() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubUpdateURLProtocol.self]
        let downloader = URLSessionUpdateDownloader(
            session: URLSession(configuration: configuration)
        )

        do {
            try await downloader.download(
                from: URL(string: "https://downloads.example.test/update.zip")!,
                to: parent.appendingPathComponent("update.zip")
            )
            XCTFail("expected HTTP failure")
        } catch {}

        XCTAssertEqual(try matchingOpenDescriptorCount(for: parent), baseline)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: parent.appendingPathComponent("update.zip").path
            )
        )
    }

    func testDownloaderRejectsNonRegularTemporaryInputBeforeCreatingDestination() throws {
        let dir = try makeTempDirectory()
        let parent = dir.appendingPathComponent("transaction", isDirectory: true)
        let nonRegularTemporary = dir.appendingPathComponent("temporary-directory", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(
            at: nonRegularTemporary,
            withIntermediateDirectories: false
        )
        let parentDescriptor = parent.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        XCTAssertGreaterThanOrEqual(parentDescriptor, 0)
        defer { _ = Darwin.close(parentDescriptor) }

        XCTAssertThrowsError(
            try URLSessionUpdateDownloader.copyDownloadedFile(
                nonRegularTemporary,
                to: "update.zip",
                under: parentDescriptor
            )
        )
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: parent.appendingPathComponent("update.zip").path
            )
        )
    }

    @MainActor
    func testDownloaderRejectsActualBytesOverLimitBeforeCreatingDestination() async throws {
        let dir = try makeTempDirectory()
        let parent = dir.appendingPathComponent("transaction", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        let destination = parent.appendingPathComponent("update.zip")
        StubUpdateURLProtocol.responseData = Data("too-large".utf8)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubUpdateURLProtocol.self]
        let downloader = URLSessionUpdateDownloader(
            session: URLSession(configuration: configuration),
            maximumBytes: 4
        )

        do {
            try await downloader.download(
                from: URL(string: "https://downloads.example.test/update.zip")!,
                to: destination
            )
            XCTFail("expected actual byte limit failure")
        } catch let failure as UpdateFailure {
            XCTAssertEqual(failure, .downloadFailed("download exceeded the 4-byte limit"))
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    @MainActor
    func testDownloaderCancelsStreamingResponseAsSoonAsActualBytesExceedLimit() async throws {
        let dir = try makeTempDirectory()
        let parent = dir.appendingPathComponent("transaction", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        let destination = parent.appendingPathComponent("update.zip")
        let stopped = expectation(description: "streaming transport was cancelled")
        let chunks = Array(
            repeating: Data(repeating: 0x5A, count: 256 * 1024),
            count: 20
        )
        StreamingUpdateURLProtocol.configure(
            chunks: chunks,
            deliveryInterval: 0.01,
            onStop: { stopped.fulfill() }
        )
        defer { StreamingUpdateURLProtocol.reset() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StreamingUpdateURLProtocol.self]
        let downloader = URLSessionUpdateDownloader(
            session: URLSession(configuration: configuration),
            maximumBytes: 300 * 1024
        )

        do {
            try await downloader.download(
                from: URL(string: "https://downloads.example.test/chunked-update.zip")!,
                to: destination
            )
            XCTFail("expected streaming byte limit failure")
        } catch let failure as UpdateFailure {
            XCTAssertEqual(
                failure,
                .downloadFailed("download exceeded the 307200-byte limit")
            )
        }
        await fulfillment(of: [stopped], timeout: 2)

        XCTAssertLessThanOrEqual(
            StreamingUpdateURLProtocol.deliveredChunkCount,
            3,
            "the downloader must cancel near the 300 KiB limit, not after the 5 MiB response completes"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    @MainActor
    func testDownloaderReportsTimeoutClearly() async throws {
        let dir = try makeTempDirectory()
        let parent = dir.appendingPathComponent("transaction", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        StubUpdateURLProtocol.configureFailure(URLError(.timedOut))
        defer { StubUpdateURLProtocol.reset() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubUpdateURLProtocol.self]
        let downloader = URLSessionUpdateDownloader(
            session: URLSession(configuration: configuration)
        )

        do {
            try await downloader.download(
                from: URL(string: "https://downloads.example.test/update.zip")!,
                to: parent.appendingPathComponent("update.zip")
            )
            XCTFail("expected timeout")
        } catch let failure as UpdateFailure {
            XCTAssertEqual(
                failure,
                .downloadFailed(
                    "download timed out (60-second request timeout or 30-minute total timeout)"
                )
            )
        }
    }

    @MainActor
    func testDownloaderReportsCancellationClearly() async throws {
        let dir = try makeTempDirectory()
        let parent = dir.appendingPathComponent("transaction", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        StubUpdateURLProtocol.configureFailure(URLError(.cancelled))
        defer { StubUpdateURLProtocol.reset() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubUpdateURLProtocol.self]
        let downloader = URLSessionUpdateDownloader(
            session: URLSession(configuration: configuration)
        )

        do {
            try await downloader.download(
                from: URL(string: "https://downloads.example.test/update.zip")!,
                to: parent.appendingPathComponent("update.zip")
            )
            XCTFail("expected cancellation")
        } catch let failure as UpdateFailure {
            XCTAssertEqual(failure, .downloadFailed("download was cancelled"))
        }
    }

    func testZipExtractorUsesExactExplicitStagingRoot() throws {
        let dir = try makeTempDirectory()
        let source = dir.appendingPathComponent("source")
        let app = try makeFakeApp(bundleID: "com.nusto.app", root: source)
        let zip = dir.appendingPathComponent("nusto.zip")
        try run("/usr/bin/zip", arguments: ["-qry", zip.path, app.lastPathComponent], directory: source)
        let explicitRoot = dir.appendingPathComponent("transaction/Staging", isDirectory: true)
        try FileManager.default.createDirectory(
            at: explicitRoot,
            withIntermediateDirectories: true
        )

        let extracted = try ZipUpdateArchiveExtractor()
            .extractApp(from: zip, version: "0.2.0", stagingRoot: explicitRoot)

        XCTAssertEqual(extracted, explicitRoot.appendingPathComponent("Nusto.app", isDirectory: true))
    }

    func testZipExtractorDoesNotCreateMissingStagingRoot() throws {
        let dir = try makeTempDirectory()
        let missingStaging = dir.appendingPathComponent("missing/Staging", isDirectory: true)

        XCTAssertThrowsError(
            try ZipUpdateArchiveExtractor().extractApp(
                from: dir.appendingPathComponent("missing.zip"),
                version: "0.2.0",
                stagingRoot: missingStaging
            )
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingStaging.path))
    }

    func testZipExtractorRejectsStagingIdentityReplacementDuringDitto() throws {
        let dir = try makeTempDirectory()
        let staging = dir.appendingPathComponent("Staging", isDirectory: true)
        let displaced = dir.appendingPathComponent("displaced", isDirectory: true)
        let outside = dir.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        let extractor = ZipUpdateArchiveExtractor(runDitto: { _, destination in
            try FileManager.default.moveItem(at: destination, to: displaced)
            try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: outside)
            try FileManager.default.createDirectory(
                at: outside.appendingPathComponent("Nusto.app/Contents", isDirectory: true),
                withIntermediateDirectories: true
            )
            try Data().write(to: outside.appendingPathComponent("Nusto.app/Contents/Info.plist"))
        })

        XCTAssertThrowsError(
            try extractor.extractApp(
                from: dir.appendingPathComponent("unused.zip"),
                version: "0.2.0",
                stagingRoot: staging
            )
        ) { error in
            guard case .extractionFailed = error as? UpdateFailure else {
                return XCTFail("Expected extractionFailed, got \(error)")
            }
        }
    }

    func testSHA256HexMatchesKnownValue() throws {
        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("payload.txt")
        try Data("hello".utf8).write(to: file)

        let digest = try CryptoKitUpdateHasher().sha256Hex(of: file)

        XCTAssertEqual(digest, "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
    }

    func testSHA256HexMatchesAcrossMultipleReadChunks() throws {
        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("multi-chunk-payload.bin")
        let payload = Data(repeating: 0xA5, count: 2 * 1024 * 1024 + 17)
        try payload.write(to: file)
        let expected = SHA256.hash(data: payload)
            .map { String(format: "%02x", $0) }
            .joined()

        let digest = try CryptoKitUpdateHasher().sha256Hex(of: file)

        XCTAssertEqual(digest, expected)
    }

    func testBundleVerifierAcceptsMatchingBundleIDAndExactNewerVersion() throws {
        let app = try makeFakeApp(bundleID: "com.nusto.app", version: "0.2.0")

        try BundleUpdateVerifier().verifyBundle(
            at: app,
            expectedBundleID: "com.nusto.app",
            targetVersion: "0.2.0",
            currentVersion: "0.1.0"
        )
    }

    func testBundleVerifierRejectsMismatchedBundleID() throws {
        let app = try makeFakeApp(bundleID: "com.other.app", version: "0.2.0")

        XCTAssertThrowsError(
            try BundleUpdateVerifier().verifyBundle(
                at: app,
                expectedBundleID: "com.nusto.app",
                targetVersion: "0.2.0",
                currentVersion: "0.1.0"
            )
        ) { error in
            XCTAssertEqual(error as? UpdateFailure, .bundleIDMismatch)
        }
    }

    func testBundleVerifierRejectsMismatchedTargetVersion() throws {
        let app = try makeFakeApp(bundleID: "com.nusto.app", version: "0.1.5")

        XCTAssertThrowsError(
            try BundleUpdateVerifier().verifyBundle(
                at: app,
                expectedBundleID: "com.nusto.app",
                targetVersion: "0.2.0",
                currentVersion: "0.1.0"
            )
        ) { error in
            XCTAssertEqual(error as? UpdateFailure, .bundleVersionMismatch)
        }
    }

    func testBundleVerifierRejectsTargetVersionNotNewerThanCurrentVersion() throws {
        let app = try makeFakeApp(bundleID: "com.nusto.app", version: "0.1.0")

        XCTAssertThrowsError(
            try BundleUpdateVerifier().verifyBundle(
                at: app,
                expectedBundleID: "com.nusto.app",
                targetVersion: "0.1.0",
                currentVersion: "0.1.0"
            )
        ) { error in
            XCTAssertEqual(error as? UpdateFailure, .invalidVersion)
        }
    }

    func testZipExtractorFindsNustoApp() throws {
        let dir = try makeTempDirectory()
        let app = try makeFakeApp(bundleID: "com.nusto.app", root: dir.appendingPathComponent("source"))
        let zip = dir.appendingPathComponent("nusto.zip")
        try run("/usr/bin/zip", arguments: ["-qry", zip.path, app.lastPathComponent], directory: app.deletingLastPathComponent())

        let staging = dir.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        let extracted = try ZipUpdateArchiveExtractor()
            .extractApp(from: zip, version: "0.2.0", stagingRoot: staging)

        XCTAssertEqual(extracted.lastPathComponent, "Nusto.app")
        XCTAssertTrue(FileManager.default.fileExists(atPath: extracted.appendingPathComponent("Contents/Info.plist").path))
    }

    func testZipExtractorRejectsInvalidVersionBeforeTouchingEscapedPath() throws {
        let dir = try makeTempDirectory()
        let staging = dir.appendingPathComponent("staging", isDirectory: true)
        let escape = dir.appendingPathComponent("escape", isDirectory: true)
        let sentinel = escape.appendingPathComponent("sentinel.txt")
        try FileManager.default.createDirectory(at: escape, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: sentinel)

        XCTAssertThrowsError(
            try ZipUpdateArchiveExtractor()
                .extractApp(
                    from: dir.appendingPathComponent("missing.zip"),
                    version: "../escape",
                    stagingRoot: staging
                )
        ) { error in
            XCTAssertEqual(error as? UpdateFailure, .invalidVersion)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: sentinel.path))
    }

    func testZipExtractorRejectsNestedNustoApp() throws {
        let dir = try makeTempDirectory()
        let source = dir.appendingPathComponent("source")
        _ = try makeFakeApp(bundleID: "com.nusto.app", root: source.appendingPathComponent("Payload"))
        let zip = dir.appendingPathComponent("nusto.zip")
        try run("/usr/bin/zip", arguments: ["-qry", zip.path, "Payload"], directory: source)
        let staging = dir.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)

        XCTAssertThrowsError(
            try ZipUpdateArchiveExtractor()
                .extractApp(
                    from: zip,
                    version: "0.2.0",
                    stagingRoot: staging
                )
        ) { error in
            guard case .extractionFailed = error as? UpdateFailure else {
                return XCTFail("Expected extractionFailed, got \(error)")
            }
        }
    }

    func testZipExtractorRejectsDuplicateNustoApps() throws {
        let dir = try makeTempDirectory()
        let source = dir.appendingPathComponent("source")
        _ = try makeFakeApp(bundleID: "com.nusto.app", root: source)
        _ = try makeFakeApp(bundleID: "com.nusto.app", root: source.appendingPathComponent("Payload"))
        let zip = dir.appendingPathComponent("nusto.zip")
        try run("/usr/bin/zip", arguments: ["-qry", zip.path, "Nusto.app", "Payload"], directory: source)
        let staging = dir.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)

        XCTAssertThrowsError(
            try ZipUpdateArchiveExtractor()
                .extractApp(
                    from: zip,
                    version: "0.2.0",
                    stagingRoot: staging
                )
        ) { error in
            guard case .extractionFailed = error as? UpdateFailure else {
                return XCTFail("Expected extractionFailed, got \(error)")
            }
        }
    }

    func testZipExtractorRejectsSymlinkNustoApp() throws {
        let dir = try makeTempDirectory()
        let source = dir.appendingPathComponent("source")
        let realApp = try makeFakeApp(bundleID: "com.nusto.app", root: source.appendingPathComponent("Real"))
        try FileManager.default.createSymbolicLink(
            at: source.appendingPathComponent("Nusto.app"),
            withDestinationURL: realApp
        )
        let zip = dir.appendingPathComponent("nusto.zip")
        try run("/usr/bin/zip", arguments: ["-qry", "--symlinks", zip.path, "Nusto.app"], directory: source)
        let staging = dir.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)

        XCTAssertThrowsError(
            try ZipUpdateArchiveExtractor()
                .extractApp(
                    from: zip,
                    version: "0.2.0",
                    stagingRoot: staging
                )
        ) { error in
            guard case .extractionFailed = error as? UpdateFailure else {
                return XCTFail("Expected extractionFailed, got \(error)")
            }
        }
    }

    func testSignatureVerifierRejectsEmptySigningRequirementWithDiagnosticFailure() {
        XCTAssertThrowsError(
            try MacCodeSignatureVerifier().verifySignature(
                at: Bundle.main.bundleURL,
                requirement: UpdateSigningRequirement(teamID: nil, commonName: nil)
            )
        ) { error in
            XCTAssertEqual(error as? UpdateFailure, .missingSigningRequirement)
        }
    }

    func testSigningIdentityUsesStableTeamIDWhenCertificateNameChanges() {
        XCTAssertTrue(UpdateSigningIdentityPolicy.matches(
            requirement: UpdateSigningRequirement(
                teamID: "TEAM123",
                commonName: "Developer ID Application: Old Name"
            ),
            actualTeamID: "TEAM123",
            actualCommonNames: ["Developer ID Application: New Name"]
        ))
    }

    func testSigningIdentityRejectsDifferentTeamIDEvenWhenCertificateNameMatches() {
        XCTAssertFalse(UpdateSigningIdentityPolicy.matches(
            requirement: UpdateSigningRequirement(
                teamID: "TEAM123",
                commonName: "Developer ID Application: Same Name"
            ),
            actualTeamID: "TEAM999",
            actualCommonNames: ["Developer ID Application: Same Name"]
        ))
    }

    func testSigningIdentityFallsBackToCertificateNameOnlyWithoutTeamID() {
        XCTAssertTrue(UpdateSigningIdentityPolicy.matches(
            requirement: UpdateSigningRequirement(
                teamID: nil,
                commonName: "Developer ID Application: Nusto"
            ),
            actualTeamID: nil,
            actualCommonNames: ["Developer ID Application: Nusto"]
        ))
    }

    func testSigningIdentityRejectsEmptyRequirement() {
        XCTAssertFalse(UpdateSigningIdentityPolicy.matches(
            requirement: UpdateSigningRequirement(teamID: nil, commonName: nil),
            actualTeamID: "TEAM123",
            actualCommonNames: ["Developer ID Application: Nusto"]
        ))
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nusto-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeFakeApp(bundleID: String, version: String = "0.2.0", root: URL? = nil) throws -> URL {
        let base: URL
        if let root {
            base = root
        } else {
            base = try makeTempDirectory()
        }
        let app = base.appendingPathComponent("Nusto.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleExecutable": "Nusto",
            "CFBundleIdentifier": bundleID,
            "CFBundleName": "Nusto",
            "CFBundleShortVersionString": version
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        return app
    }

    private func run(_ executable: String, arguments: [String], directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    private func matchingOpenDescriptorCount(for directory: URL) throws -> Int {
        var expected = stat()
        guard directory.path.withCString({ Darwin.lstat($0, &expected) }) == 0 else {
            throw POSIXError(.EIO)
        }
        return try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").reduce(0) {
            count, name in
            guard let descriptor = Int32(name) else { return count }
            var info = stat()
            guard Darwin.fstat(descriptor, &info) == 0 else { return count }
            return count + (info.st_dev == expected.st_dev && info.st_ino == expected.st_ino ? 1 : 0)
        }
    }
}

private final class StubUpdateURLProtocol: URLProtocol, @unchecked Sendable {
    private static let state = StubUpdateURLProtocolState()

    static var responseData: Data {
        get { state.responseData }
        set { state.configureImmediateResponse(data: newValue, statusCode: 200) }
    }

    static func configureImmediateResponse(data: Data, statusCode: Int) {
        state.configureImmediateResponse(data: data, statusCode: statusCode)
    }

    static func configureSuspendedResponse(
        data: Data,
        onStart: @escaping () -> Void
    ) {
        state.configureSuspendedResponse(data: data, onStart: onStart)
    }

    static func configureFailure(_ error: Error) {
        state.configureFailure(error)
    }

    static func resumeSuspendedResponse() {
        state.resumeSuspendedResponse()
    }

    static func reset() {
        state.reset()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.state.start(self)
    }

    fileprivate func finishLoading(with data: Data, statusCode: Int) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    fileprivate func failLoading(with error: Error) {
        client?.urlProtocol(self, didFailWithError: error)
    }

    override func stopLoading() {}
}

private final class StubUpdateURLProtocolState: @unchecked Sendable {
    private let lock = NSLock()
    private var storedResponseData = Data()
    private var statusCode = 200
    private var suspended = false
    private var onStart: (() -> Void)?
    private var pending: [StubUpdateURLProtocol] = []
    private var storedError: Error?

    var responseData: Data {
        lock.withLock { storedResponseData }
    }

    func configureImmediateResponse(data: Data, statusCode: Int) {
        lock.withLock {
            storedResponseData = data
            self.statusCode = statusCode
            suspended = false
            onStart = nil
            pending = []
            storedError = nil
        }
    }

    func configureFailure(_ error: Error) {
        lock.withLock {
            storedResponseData = Data()
            statusCode = 0
            suspended = false
            onStart = nil
            pending = []
            storedError = error
        }
    }

    func configureSuspendedResponse(data: Data, onStart: @escaping () -> Void) {
        lock.withLock {
            storedResponseData = data
            statusCode = 200
            suspended = true
            self.onStart = onStart
            pending = []
            storedError = nil
        }
    }

    func start(_ urlProtocol: StubUpdateURLProtocol) {
        let action = lock.withLock { () -> (Data, Int, (() -> Void)?, Bool, Error?) in
            let action = (storedResponseData, statusCode, onStart, suspended, storedError)
            onStart = nil
            if suspended {
                pending.append(urlProtocol)
            }
            return action
        }
        action.2?()
        if !action.3 {
            if let error = action.4 {
                urlProtocol.failLoading(with: error)
            } else {
                urlProtocol.finishLoading(with: action.0, statusCode: action.1)
            }
        }
    }

    func resumeSuspendedResponse() {
        let action = lock.withLock { () -> (Data, Int, [StubUpdateURLProtocol]) in
            suspended = false
            let protocols = pending
            pending = []
            return (storedResponseData, statusCode, protocols)
        }
        action.2.forEach { $0.finishLoading(with: action.0, statusCode: action.1) }
    }

    func reset() {
        lock.withLock {
            storedResponseData = Data()
            statusCode = 200
            suspended = false
            onStart = nil
            pending = []
            storedError = nil
        }
    }
}

private final class StreamingUpdateURLProtocol: URLProtocol, @unchecked Sendable {
    private static let state = StreamingUpdateURLProtocolState()

    static var deliveredChunkCount: Int {
        state.deliveredChunkCount
    }

    static func configure(
        chunks: [Data],
        deliveryInterval: TimeInterval,
        onStop: @escaping () -> Void
    ) {
        state.configure(
            chunks: chunks,
            deliveryInterval: deliveryInterval,
            onStop: onStop
        )
    }

    static func reset() {
        state.reset()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.state.start(self)
    }

    override func stopLoading() {
        Self.state.stop()
    }

    fileprivate func beginResponse() {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["transfer-encoding": "chunked"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }

    fileprivate func deliver(_ data: Data) {
        client?.urlProtocol(self, didLoad: data)
    }

    fileprivate func finishResponse() {
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class StreamingUpdateURLProtocolState: @unchecked Sendable {
    private enum DeliveryAction {
        case stop
        case finish
        case data(Data)
    }

    private let lock = NSLock()
    private let deliveryQueue = DispatchQueue(label: "nusto.tests.streaming-update")
    private var chunks: [Data] = []
    private var deliveryInterval: TimeInterval = 0
    private var nextChunkIndex = 0
    private var stopped = false
    private var onStop: (() -> Void)?

    var deliveredChunkCount: Int {
        lock.withLock { nextChunkIndex }
    }

    func configure(
        chunks: [Data],
        deliveryInterval: TimeInterval,
        onStop: @escaping () -> Void
    ) {
        lock.withLock {
            self.chunks = chunks
            self.deliveryInterval = deliveryInterval
            nextChunkIndex = 0
            stopped = false
            self.onStop = onStop
        }
    }

    func start(_ urlProtocol: StreamingUpdateURLProtocol) {
        urlProtocol.beginResponse()
        deliverNext(to: urlProtocol)
    }

    func stop() {
        let callback = lock.withLock { () -> (() -> Void)? in
            guard !stopped else {
                return nil
            }
            stopped = true
            let callback = onStop
            onStop = nil
            return callback
        }
        callback?()
    }

    func reset() {
        lock.withLock {
            chunks = []
            deliveryInterval = 0
            nextChunkIndex = 0
            stopped = true
            onStop = nil
        }
    }

    private func deliverNext(to urlProtocol: StreamingUpdateURLProtocol) {
        let delay = lock.withLock { deliveryInterval }
        deliveryQueue.asyncAfter(deadline: .now() + delay) { [weak self, weak urlProtocol] in
            guard let self, let urlProtocol else {
                return
            }
            let action = self.lock.withLock { () -> DeliveryAction in
                guard !self.stopped else {
                    return .stop
                }
                guard self.nextChunkIndex < self.chunks.count else {
                    return .finish
                }
                let data = self.chunks[self.nextChunkIndex]
                self.nextChunkIndex += 1
                return .data(data)
            }
            switch action {
            case .stop:
                return
            case .finish:
                urlProtocol.finishResponse()
            case .data(let data):
                urlProtocol.deliver(data)
                self.deliverNext(to: urlProtocol)
            }
        }
    }
}
