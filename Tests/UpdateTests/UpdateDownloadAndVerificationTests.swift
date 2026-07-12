import XCTest
@testable import Nusto

final class UpdateDownloadAndVerificationTests: XCTestCase {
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
}

private final class StubUpdateURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responseData = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.responseData)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
