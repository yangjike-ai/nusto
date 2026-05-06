import CryptoKit
import Foundation
import Security

final class URLSessionUpdateDownloader: UpdateDownloading {
    private let session: URLSession
    private let downloadDirectory: URL
    private let destinationFactory: UpdateDownloadDestinationFactory

    init(
        session: URLSession = .shared,
        downloadDirectory: URL = UpdateDirectories.defaultDownloadsDirectory(),
        destinationFactory: UpdateDownloadDestinationFactory = UpdateDownloadDestinationFactory()
    ) {
        self.session = session
        self.downloadDirectory = downloadDirectory
        self.destinationFactory = destinationFactory
    }

    func download(from url: URL) async throws -> URL {
        try FileManager.default.createDirectory(at: downloadDirectory, withIntermediateDirectories: true)

        let (temporaryURL, response) = try await session.download(from: url)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            throw UpdateFailure.downloadFailed("server returned a non-success status")
        }

        let destination = destinationFactory.destination(for: url, in: downloadDirectory)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.moveItem(at: temporaryURL, to: destination)
        return destination
    }
}

struct UpdateDownloadDestinationFactory {
    private let uniqueDirectoryName: () -> String

    init(uniqueDirectoryName: @escaping () -> String = { UUID().uuidString }) {
        self.uniqueDirectoryName = uniqueDirectoryName
    }

    func destination(for url: URL, in downloadDirectory: URL) -> URL {
        downloadDirectory
            .appendingPathComponent(uniqueDirectoryName(), isDirectory: true)
            .appendingPathComponent("nusto-update.zip")
    }
}

final class CryptoKitUpdateHasher: UpdateHashing {
    func sha256Hex(of fileURL: URL) throws -> String {
        let data = try Data(contentsOf: fileURL)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

final class ZipUpdateArchiveExtractor: UpdateArchiveExtracting {
    private let stagingDirectory: URL

    init(stagingDirectory: URL = UpdateDirectories.defaultStagingDirectory()) {
        self.stagingDirectory = stagingDirectory
    }

    func extractApp(from zipURL: URL, version: String) throws -> URL {
        guard UpdateSemanticVersion.isValidNumericDotVersion(version) else {
            throw UpdateFailure.invalidVersion
        }

        let target = stagingDirectory.appendingPathComponent(version, isDirectory: true)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

        try runDitto(zipURL: zipURL, destination: target)

        guard let app = findRootNustoApp(in: target) else {
            throw UpdateFailure.extractionFailed("zip did not contain Nusto.app")
        }
        guard FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Info.plist").path) else {
            throw UpdateFailure.extractionFailed("Nusto.app did not contain Contents/Info.plist")
        }
        return app
    }

    private func runDitto(zipURL: URL, destination: URL) throws {
        // Use `ditto -x -k` rather than `unzip` so macOS extended attributes,
        // symlinks, and HFS metadata round-trip cleanly. Required because the
        // server packages with `ditto -c -k --keepParent`; an unzip-extracted
        // bundle fails `codesign --verify --strict` ("a sealed resource is
        // missing or invalid"), breaking signature verification on update.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zipURL.path, destination.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateFailure.extractionFailed("ditto exited with status \(process.terminationStatus)")
        }
    }

    private func findRootNustoApp(in directory: URL) -> URL? {
        let expectedApp = directory.appendingPathComponent("Nusto.app", isDirectory: true)
        let matches = nustoAppCandidates(in: directory)
        guard matches.count == 1,
              matches[0].standardizedFileURL.path == expectedApp.standardizedFileURL.path,
              isNonSymlinkDirectory(expectedApp) else {
            return nil
        }
        return expectedApp
    }

    private func nustoAppCandidates(in directory: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var matches: [URL] = []
        for case let url as URL in enumerator where url.lastPathComponent == "Nusto.app" {
            matches.append(url)
        }
        return matches
    }

    private func isNonSymlinkDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
}

final class BundleUpdateVerifier: UpdateBundleVerifying {
    func verifyBundle(at appURL: URL, expectedBundleID: String, targetVersion: String, currentVersion: String) throws {
        guard UpdateSemanticVersion(targetVersion) > UpdateSemanticVersion(currentVersion) else {
            throw UpdateFailure.invalidVersion
        }

        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String,
              let bundleVersion = plist["CFBundleShortVersionString"] as? String else {
            throw UpdateFailure.invalidBundle
        }

        guard bundleID == expectedBundleID else {
            throw UpdateFailure.bundleIDMismatch
        }

        guard bundleVersion == targetVersion else {
            throw UpdateFailure.bundleVersionMismatch
        }
    }
}

final class MacCodeSignatureVerifier: UpdateSignatureVerifying {
    static func requirementForCurrentApp(at appURL: URL) -> UpdateSigningRequirement {
        guard let staticCode = staticCode(at: appURL),
              let info = signingInformation(for: staticCode) else {
            return UpdateSigningRequirement(teamID: nil, commonName: nil)
        }

        return UpdateSigningRequirement(
            teamID: info[kSecCodeInfoTeamIdentifier as String] as? String,
            commonName: certificateCommonNames(from: info).first
        )
    }

    func verifySignature(at appURL: URL, requirement: UpdateSigningRequirement) throws {
        guard requirement.teamID != nil || requirement.commonName != nil else {
            throw UpdateFailure.missingSigningRequirement
        }

        guard let staticCode = Self.staticCode(at: appURL) else {
            throw UpdateFailure.signatureMismatch
        }

        guard SecStaticCodeCheckValidity(staticCode, SecCSFlags(), nil) == errSecSuccess else {
            throw UpdateFailure.signatureMismatch
        }

        guard let info = Self.signingInformation(for: staticCode) else {
            throw UpdateFailure.signatureMismatch
        }

        if let expectedTeamID = requirement.teamID {
            let actualTeamID = info[kSecCodeInfoTeamIdentifier as String] as? String
            guard actualTeamID == expectedTeamID else {
                throw UpdateFailure.signatureMismatch
            }
        }

        if let expectedCommonName = requirement.commonName {
            guard Self.certificateCommonNames(from: info).contains(expectedCommonName) else {
                throw UpdateFailure.signatureMismatch
            }
        }
    }

    private static func staticCode(at appURL: URL) -> SecStaticCode? {
        var staticCode: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(appURL as CFURL, SecCSFlags(), &staticCode)
        guard status == errSecSuccess else {
            return nil
        }
        return staticCode
    }

    private static func signingInformation(for staticCode: SecStaticCode) -> [String: Any]? {
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &info) == errSecSuccess else {
            return nil
        }
        return info as? [String: Any]
    }

    private static func certificateCommonNames(from info: [String: Any]) -> [String] {
        let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        return certificates.compactMap { SecCertificateCopySubjectSummary($0) as String? }
    }
}

enum UpdateDirectories {
    static func defaultDownloadsDirectory() -> URL {
        defaultBaseDirectory()
            .appendingPathComponent("Updates", isDirectory: true)
            .appendingPathComponent("Downloads", isDirectory: true)
    }

    static func defaultStagingDirectory() -> URL {
        defaultBaseDirectory()
            .appendingPathComponent("Updates", isDirectory: true)
            .appendingPathComponent("Staging", isDirectory: true)
    }

    private static func defaultBaseDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Nusto", isDirectory: true)
    }
}
