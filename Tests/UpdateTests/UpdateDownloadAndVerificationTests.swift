import XCTest
@testable import Nusto

final class UpdateDownloadAndVerificationTests: XCTestCase {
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

        let extracted = try ZipUpdateArchiveExtractor(stagingDirectory: dir.appendingPathComponent("staging"))
            .extractApp(from: zip, version: "0.2.0")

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
            try ZipUpdateArchiveExtractor(stagingDirectory: staging)
                .extractApp(from: dir.appendingPathComponent("missing.zip"), version: "../escape")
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

        XCTAssertThrowsError(
            try ZipUpdateArchiveExtractor(stagingDirectory: dir.appendingPathComponent("staging"))
                .extractApp(from: zip, version: "0.2.0")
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

        XCTAssertThrowsError(
            try ZipUpdateArchiveExtractor(stagingDirectory: dir.appendingPathComponent("staging"))
                .extractApp(from: zip, version: "0.2.0")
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

        XCTAssertThrowsError(
            try ZipUpdateArchiveExtractor(stagingDirectory: dir.appendingPathComponent("staging"))
                .extractApp(from: zip, version: "0.2.0")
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

    func testDownloadDestinationsAreUnique() {
        var names = ["first", "second"].makeIterator()
        let factory = UpdateDownloadDestinationFactory(uniqueDirectoryName: {
            names.next() ?? "fallback"
        })
        let base = URL(fileURLWithPath: "/tmp/downloads", isDirectory: true)
        let url = URL(string: "https://downloads.example.test/nusto.zip")!

        let first = factory.destination(for: url, in: base)
        let second = factory.destination(for: url, in: base)

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first, base.appendingPathComponent("first", isDirectory: true).appendingPathComponent("nusto-update.zip"))
        XCTAssertEqual(second, base.appendingPathComponent("second", isDirectory: true).appendingPathComponent("nusto-update.zip"))
    }

    func testDownloadDestinationIgnoresEscapedPathSeparatorsInRemoteBasename() {
        let factory = UpdateDownloadDestinationFactory(uniqueDirectoryName: { "download-id" })
        let base = URL(fileURLWithPath: "/tmp/downloads", isDirectory: true)
        let url = URL(string: "https://downloads.example.test/%2e%2e%2Fshared.zip")!

        let destination = factory.destination(for: url, in: base)

        XCTAssertEqual(
            destination,
            base.appendingPathComponent("download-id", isDirectory: true).appendingPathComponent("nusto-update.zip")
        )
        XCTAssertEqual(destination.deletingLastPathComponent(), base.appendingPathComponent("download-id", isDirectory: true))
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
