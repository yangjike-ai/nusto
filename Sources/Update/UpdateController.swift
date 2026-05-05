import Combine
import Foundation

@MainActor
protocol UpdateControllerEnvironment: AnyObject {
    var currentVersion: String { get }
    var expectedBundleID: String { get }
    var signingRequirement: UpdateSigningRequirement { get }
    var downloader: UpdateDownloading { get }
    var hasher: UpdateHashing { get }
    var extractor: UpdateArchiveExtracting { get }
    var bundleVerifier: UpdateBundleVerifying { get }
    var signatureVerifier: UpdateSignatureVerifying { get }
    var installer: UpdateInstalling { get }
}

@MainActor
protocol UpdateDownloading: AnyObject {
    func download(from url: URL) async throws -> URL
}

protocol UpdateHashing: AnyObject {
    func sha256Hex(of fileURL: URL) throws -> String
}

protocol UpdateArchiveExtracting: AnyObject {
    func extractApp(from zipURL: URL, version: String) throws -> URL
}

protocol UpdateBundleVerifying: AnyObject {
    func verifyBundle(at appURL: URL, expectedBundleID: String, targetVersion: String, currentVersion: String) throws
}

protocol UpdateSignatureVerifying: AnyObject {
    func verifySignature(at appURL: URL, requirement: UpdateSigningRequirement) throws
}

@MainActor
protocol UpdateInstalling: AnyObject {
    func installAndRelaunch(ready: UpdateReady) throws
}

@MainActor
final class UpdateController: ObservableObject, HeartbeatUpdateSink {
    @Published private(set) var state: UpdateState = .idle

    private let environment: UpdateControllerEnvironment
    private var inFlightVersions: Set<String> = []
    private var completedVersions: Set<String> = []
    private var deferredReadyUpdates: [String: UpdateReady] = [:]
    private var currentCandidateVersion: String?
    private var visibleReadyUpdate: UpdateReady?

    init(environment: UpdateControllerEnvironment) {
        self.environment = environment
    }

    func heartbeatDidFindUpdate(_ update: HeartbeatUpdateInfo) {
        Task { @MainActor in
            await self.processHeartbeatUpdate(update)
        }
    }

    func processHeartbeatUpdate(_ update: HeartbeatUpdateInfo) async {
        let version = update.version?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await process(update)
        } catch let failure as UpdateFailure {
            applyFailure(failure, for: version)
        } catch {
            applyFailure(.downloadFailed(error.localizedDescription), for: version)
        }
    }

    func installReadyUpdate() {
        guard case .readyToInstall(let ready) = state else {
            return
        }

        state = .installing(version: ready.targetVersion)
        do {
            try environment.installer.installAndRelaunch(ready: ready)
        } catch {
            if isStagedPayloadFailure(error) {
                clearReadyUpdate(for: ready.targetVersion)
                state = .failed(.installFailed(error.localizedDescription))
            } else {
                state = .readyToInstall(ready)
            }
        }
    }

    private func process(_ update: HeartbeatUpdateInfo) async throws {
        guard let rawVersion = update.version?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawVersion.isEmpty else {
            throw UpdateFailure.missingVersion
        }

        guard UpdateSemanticVersion.isValidNumericDotVersion(rawVersion) else {
            throw UpdateFailure.invalidVersion
        }

        guard UpdateSemanticVersion(rawVersion) > UpdateSemanticVersion(environment.currentVersion) else {
            return
        }

        guard !completedVersions.contains(rawVersion),
              !inFlightVersions.contains(rawVersion),
              deferredReadyUpdates[rawVersion] == nil,
              !isOlderThanReadyVersion(rawVersion) else {
            return
        }

        guard let rawDownloadURL = update.downloadUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              let downloadURL = URL(string: rawDownloadURL),
              downloadURL.scheme?.lowercased() == "https",
              let downloadHost = downloadURL.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !downloadHost.isEmpty else {
            throw UpdateFailure.invalidDownloadURL
        }

        guard let expectedSHA256 = update.sha256?.trimmingCharacters(in: .whitespacesAndNewlines),
              !expectedSHA256.isEmpty else {
            throw UpdateFailure.missingSHA256
        }

        inFlightVersions.insert(rawVersion)
        updateCurrentCandidate(with: rawVersion)
        defer {
            inFlightVersions.remove(rawVersion)
        }

        if shouldApplyProgress(for: rawVersion) {
            state = .downloading(version: rawVersion)
        }
        let zipURL = try await download(from: downloadURL)

        if shouldApplyProgress(for: rawVersion) {
            state = .verifying(version: rawVersion)
        }
        let actualSHA256 = try hash(zipURL)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard actualSHA256.lowercased() == expectedSHA256.lowercased() else {
            throw UpdateFailure.sha256Mismatch
        }

        let appURL = try extractApp(from: zipURL, version: rawVersion)
        try verifyBundle(at: appURL, targetVersion: rawVersion)
        try verifySignature(at: appURL)

        let ready = UpdateReady(
            currentVersion: environment.currentVersion,
            targetVersion: rawVersion,
            notes: update.notes,
            mandatory: update.mandatory,
            minSupportedVersion: update.minSupportedVersion,
            stagedAppURL: appURL,
            publishedAt: update.publishedAt
        )
        applyReady(ready)
    }

    private func download(from url: URL) async throws -> URL {
        do {
            return try await environment.downloader.download(from: url)
        } catch let failure as UpdateFailure {
            throw failure
        } catch {
            throw UpdateFailure.downloadFailed(error.localizedDescription)
        }
    }

    private func hash(_ fileURL: URL) throws -> String {
        do {
            return try environment.hasher.sha256Hex(of: fileURL)
        } catch let failure as UpdateFailure {
            throw failure
        } catch {
            throw UpdateFailure.sha256Mismatch
        }
    }

    private func extractApp(from zipURL: URL, version: String) throws -> URL {
        do {
            return try environment.extractor.extractApp(from: zipURL, version: version)
        } catch let failure as UpdateFailure {
            throw failure
        } catch {
            throw UpdateFailure.extractionFailed(error.localizedDescription)
        }
    }

    private func verifyBundle(at appURL: URL, targetVersion: String) throws {
        do {
            try environment.bundleVerifier.verifyBundle(
                at: appURL,
                expectedBundleID: environment.expectedBundleID,
                targetVersion: targetVersion,
                currentVersion: environment.currentVersion
            )
        } catch let failure as UpdateFailure {
            throw failure
        } catch {
            throw UpdateFailure.invalidBundle
        }
    }

    private func verifySignature(at appURL: URL) throws {
        do {
            try environment.signatureVerifier.verifySignature(at: appURL, requirement: environment.signingRequirement)
        } catch let failure as UpdateFailure {
            throw failure
        } catch {
            throw UpdateFailure.signatureMismatch
        }
    }

    private func applyReady(_ ready: UpdateReady) {
        guard !isOlderThanReadyVersion(ready.targetVersion) else {
            return
        }

        guard shouldApplyTerminalState(for: ready.targetVersion) else {
            deferredReadyUpdates[ready.targetVersion] = ready
            return
        }

        promoteReady(ready)
    }

    private func promoteReady(_ ready: UpdateReady) {
        completedVersions.insert(ready.targetVersion)
        deferredReadyUpdates.removeValue(forKey: ready.targetVersion)
        removeDeferredReadyUpdates(olderThan: ready.targetVersion)
        currentCandidateVersion = ready.targetVersion
        visibleReadyUpdate = ready
        state = .readyToInstall(ready)
    }

    private func applyFailure(_ failure: UpdateFailure, for version: String?) {
        guard let version, !version.isEmpty else {
            state = .failed(failure)
            restoreBestReadyAfterFailure()
            return
        }
        guard shouldApplyFailure(for: version) else {
            return
        }

        state = .failed(failure)
        demoteCandidateAfterFinishing(version)
        restoreBestReadyAfterFailure()
    }

    private func updateCurrentCandidate(with version: String) {
        guard let currentCandidateVersion else {
            self.currentCandidateVersion = version
            return
        }

        if UpdateSemanticVersion(version) > UpdateSemanticVersion(currentCandidateVersion) {
            self.currentCandidateVersion = version
        }
    }

    private func shouldApplyFailure(for version: String) -> Bool {
        guard !isOlderThanReadyVersion(version) else {
            return false
        }
        guard let currentCandidateVersion else {
            return true
        }
        return currentCandidateVersion == version
    }

    private func shouldApplyTerminalState(for version: String) -> Bool {
        guard !isOlderThanReadyVersion(version) else {
            return false
        }
        return currentCandidateVersion == version
    }

    private func shouldApplyProgress(for version: String) -> Bool {
        currentCandidateVersion == version && !isOlderThanReadyVersion(version)
    }

    private func demoteCandidateAfterFinishing(_ version: String) {
        guard currentCandidateVersion == version else {
            return
        }

        currentCandidateVersion = highestInFlightVersion()
    }

    private func restoreBestReadyAfterFailure() {
        if let ready = highestDeferredReady(),
           !isOlderThanReadyVersion(ready.targetVersion),
           !isOlderThanCurrentCandidate(ready.targetVersion) {
            promoteReady(ready)
            return
        }

        guard let ready = visibleReadyUpdate,
              !isOlderThanCurrentCandidate(ready.targetVersion) else {
            return
        }

        state = .readyToInstall(ready)
    }

    private func highestDeferredReady() -> UpdateReady? {
        deferredReadyUpdates.values.max { lhs, rhs in
            UpdateSemanticVersion(lhs.targetVersion) < UpdateSemanticVersion(rhs.targetVersion)
        }
    }

    private func highestInFlightVersion() -> String? {
        inFlightVersions.max { lhs, rhs in
            UpdateSemanticVersion(lhs) < UpdateSemanticVersion(rhs)
        }
    }

    private func removeDeferredReadyUpdates(olderThan version: String) {
        deferredReadyUpdates = deferredReadyUpdates.filter { candidateVersion, _ in
            UpdateSemanticVersion(candidateVersion) >= UpdateSemanticVersion(version)
        }
    }

    private func clearReadyUpdate(for version: String) {
        completedVersions.remove(version)
        deferredReadyUpdates.removeValue(forKey: version)
        if visibleReadyUpdate?.targetVersion == version {
            visibleReadyUpdate = nil
        }
        if currentCandidateVersion == version {
            currentCandidateVersion = highestInFlightVersion()
        }
    }

    private func isStagedPayloadFailure(_ error: Error) -> Bool {
        guard let installerError = error as? UpdateInstallerError else {
            return false
        }
        if case .missingStagedApp = installerError {
            return true
        }
        return false
    }

    private func isOlderThanCurrentCandidate(_ version: String) -> Bool {
        guard let currentCandidateVersion else {
            return false
        }
        return UpdateSemanticVersion(version) < UpdateSemanticVersion(currentCandidateVersion)
    }

    private func isOlderThanReadyVersion(_ version: String) -> Bool {
        guard let ready = visibleReadyUpdate else {
            return false
        }
        return UpdateSemanticVersion(version) < UpdateSemanticVersion(ready.targetVersion)
    }
}

extension UpdateController {
    convenience init() {
        self.init(environment: LiveUpdateEnvironment())
    }
}

@MainActor
final class LiveUpdateEnvironment: UpdateControllerEnvironment {
    let currentVersion: String
    let expectedBundleID: String
    let signingRequirement: UpdateSigningRequirement
    let downloader: UpdateDownloading
    let hasher: UpdateHashing
    let extractor: UpdateArchiveExtracting
    let bundleVerifier: UpdateBundleVerifying
    let signatureVerifier: UpdateSignatureVerifying
    let installer: UpdateInstalling

    init(bundle: Bundle = .main) {
        currentVersion = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        expectedBundleID = bundle.bundleIdentifier ?? "com.nusto.app"
        signingRequirement = MacCodeSignatureVerifier.requirementForCurrentApp(at: bundle.bundleURL)
        downloader = URLSessionUpdateDownloader()
        hasher = CryptoKitUpdateHasher()
        extractor = ZipUpdateArchiveExtractor()
        bundleVerifier = BundleUpdateVerifier()
        signatureVerifier = MacCodeSignatureVerifier()
        installer = HelperScriptUpdateInstaller()
    }
}
