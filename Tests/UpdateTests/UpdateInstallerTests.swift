import XCTest
@testable import Nusto

@MainActor
final class UpdateInstallerTests: XCTestCase {
    func testInstallScriptQuotesPathsAndRelaunchesStagedApp() {
        let script = InstallScriptBuilder.script(
            currentPID: 1234,
            currentAppURL: URL(fileURLWithPath: "/Applications/Nusto's App.app"),
            backupAppURL: URL(fileURLWithPath: "/Applications/Nusto's App.app.backup-0.2.0-1234-ABCDEF"),
            stagedAppURL: URL(fileURLWithPath: "/Users/quying/Library/Application Support/Nusto/Updates/Staging/0.2.0/Nusto.app")
        )

        XCTAssertTrue(script.contains("while kill -0 1234"))
        XCTAssertTrue(script.contains("[ -d '/Users/quying/Library/Application Support/Nusto/Updates/Staging/0.2.0/Nusto.app' ]"))
        XCTAssertTrue(script.contains("rm -rf '/Applications/Nusto'\\''s App.app.backup-0.2.0-1234-ABCDEF'"))
        XCTAssertTrue(script.contains("mv '/Applications/Nusto'\\''s App.app' '/Applications/Nusto'\\''s App.app.backup-0.2.0-1234-ABCDEF'"))
        XCTAssertTrue(script.contains("mv '/Users/quying/Library/Application Support/Nusto/Updates/Staging/0.2.0/Nusto.app' '/Applications/Nusto'\\''s App.app'"))
        XCTAssertTrue(script.contains("open '/Applications/Nusto'\\''s App.app'"))
    }

    func testInstallScriptUsesUniqueBackupPathInsteadOfFixedBackup() {
        let script = InstallScriptBuilder.script(
            currentPID: 1234,
            currentAppURL: URL(fileURLWithPath: "/Applications/Nusto.app"),
            backupAppURL: URL(fileURLWithPath: "/Applications/Nusto.app.backup-0.2.0-1234-ABCDEF"),
            stagedAppURL: URL(fileURLWithPath: "/tmp/Nusto.app")
        )

        XCTAssertFalse(script.contains("rm -rf '/Applications/Nusto.app.backup'"))
        XCTAssertFalse(script.contains("mv '/Applications/Nusto.app' '/Applications/Nusto.app.backup'"))
        XCTAssertTrue(script.contains("mv '/Applications/Nusto.app' '/Applications/Nusto.app.backup-0.2.0-1234-ABCDEF'"))
    }

    func testInstallScriptRemovesOnlyUniqueBackupAfterSuccess() {
        let script = InstallScriptBuilder.script(
            currentPID: 1234,
            currentAppURL: URL(fileURLWithPath: "/Applications/Nusto.app"),
            backupAppURL: URL(fileURLWithPath: "/Applications/Nusto.app.backup-0.2.0-1234-ABCDEF"),
            stagedAppURL: URL(fileURLWithPath: "/tmp/Nusto.app")
        )

        XCTAssertTrue(script.contains("rm -rf '/Applications/Nusto.app.backup-0.2.0-1234-ABCDEF'"))
        XCTAssertFalse(script.contains("rm -rf '/Applications/Nusto.app.backup'"))
    }

    func testInstallScriptChecksStagedAppBeforeMovingCurrentApp() {
        let script = InstallScriptBuilder.script(
            currentPID: 1234,
            currentAppURL: URL(fileURLWithPath: "/Applications/Nusto.app"),
            backupAppURL: URL(fileURLWithPath: "/Applications/Nusto.app.backup-0.2.0-1234-ABCDEF"),
            stagedAppURL: URL(fileURLWithPath: "/tmp/Nusto.app")
        )

        let stagedCheck = script.range(of: "[ -d '/tmp/Nusto.app' ]")
        let currentMove = script.range(of: "mv '/Applications/Nusto.app' '/Applications/Nusto.app.backup-0.2.0-1234-ABCDEF'")

        XCTAssertNotNil(stagedCheck)
        XCTAssertNotNil(currentMove)
        XCTAssertTrue(stagedCheck!.lowerBound < currentMove!.lowerBound)
    }

    func testInstallScriptRestoresBackupIfReplacementFails() {
        let script = InstallScriptBuilder.script(
            currentPID: 1234,
            currentAppURL: URL(fileURLWithPath: "/Applications/Nusto.app"),
            backupAppURL: URL(fileURLWithPath: "/Applications/Nusto.app.backup-0.2.0-1234-ABCDEF"),
            stagedAppURL: URL(fileURLWithPath: "/tmp/Nusto.app")
        )

        XCTAssertTrue(script.contains("if ! mv '/tmp/Nusto.app' '/Applications/Nusto.app'; then"))
        XCTAssertTrue(script.contains("if ! mv '/Applications/Nusto.app.backup-0.2.0-1234-ABCDEF' '/Applications/Nusto.app'; then"))
        XCTAssertTrue(script.contains("exit 1"))
    }

    func testInstallScriptStopsIfCurrentAppCannotBeBackedUp() {
        let script = InstallScriptBuilder.script(
            currentPID: 1234,
            currentAppURL: URL(fileURLWithPath: "/Applications/Nusto.app"),
            backupAppURL: URL(fileURLWithPath: "/Applications/Nusto.app.backup-0.2.0-1234-ABCDEF"),
            stagedAppURL: URL(fileURLWithPath: "/tmp/Nusto.app")
        )

        XCTAssertTrue(script.contains("if ! mv '/Applications/Nusto.app' '/Applications/Nusto.app.backup-0.2.0-1234-ABCDEF'; then"))
    }

    func testShellQuoteEscapesSingleQuotes() {
        XCTAssertEqual(InstallScriptBuilder.shellQuote("/tmp/Nusto's.app"), "'/tmp/Nusto'\\''s.app'")
    }

    func testHelperWritesExecutableScriptLaunchesItAndTerminatesApp() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-installer-tests-\(UUID())", isDirectory: true)
        let stagedAppURL = tempDirectory
            .appendingPathComponent("staged app", isDirectory: true)
            .appendingPathComponent("Nusto.app", isDirectory: true)
        try FileManager.default.createDirectory(at: stagedAppURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let launcher = RecordingProcessLauncher()
        var didTerminate = false
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { URL(fileURLWithPath: "/Applications/Nusto.app") },
            processIDProvider: { 9876 },
            scriptDirectory: tempDirectory,
            processLauncher: launcher,
            appTerminator: { didTerminate = true }
        )

        try installer.installAndRelaunch(ready: UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2/../../bad version's",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: stagedAppURL,
            publishedAt: nil
        ))

        let launchedScriptURL = try XCTUnwrap(launcher.launchedScriptURLs.single)
        XCTAssertEqual(launchedScriptURL.deletingLastPathComponent(), tempDirectory)
        XCTAssertEqual(launchedScriptURL.lastPathComponent, "install-0.2_.._.._bad_version_s.zsh")
        XCTAssertTrue(FileManager.default.fileExists(atPath: launchedScriptURL.path))

        let permissions = try FileManager.default.attributesOfItem(atPath: launchedScriptURL.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o755)

        let script = try String(contentsOf: launchedScriptURL, encoding: .utf8)
        XCTAssertTrue(script.contains("while kill -0 9876"))
        XCTAssertTrue(script.contains("mv '\(stagedAppURL.path)' '/Applications/Nusto.app'"))
        XCTAssertFalse(script.contains("rm -rf '/Applications/Nusto.app.backup'"))
        XCTAssertTrue(didTerminate)
    }

    func testHelperThrowsBeforeLaunchingOrTerminatingWhenStagedAppIsMissing() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-installer-tests-\(UUID())", isDirectory: true)
        let missingStagedAppURL = tempDirectory
            .appendingPathComponent("missing", isDirectory: true)
            .appendingPathComponent("Nusto.app", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let launcher = RecordingProcessLauncher()
        var didTerminate = false
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { URL(fileURLWithPath: "/Applications/Nusto.app") },
            scriptDirectory: tempDirectory,
            processLauncher: launcher,
            appTerminator: { didTerminate = true }
        )

        XCTAssertThrowsError(try installer.installAndRelaunch(ready: UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: missingStagedAppURL,
            publishedAt: nil
        ))) { error in
            XCTAssertEqual(error as? UpdateInstallerError, .missingStagedApp(missingStagedAppURL))
        }
        XCTAssertTrue(launcher.launchedScriptURLs.isEmpty)
        XCTAssertFalse(didTerminate)
    }

    func testHelperDoesNotTerminateWhenLaunchFails() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-installer-tests-\(UUID())", isDirectory: true)
        let stagedAppURL = tempDirectory
            .appendingPathComponent("Nusto.app", isDirectory: true)
        try FileManager.default.createDirectory(at: stagedAppURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let launcher = RecordingProcessLauncher()
        launcher.error = TestError("zsh unavailable")
        var didTerminate = false
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { URL(fileURLWithPath: "/Applications/Nusto.app") },
            scriptDirectory: tempDirectory,
            processLauncher: launcher,
            appTerminator: { didTerminate = true }
        )

        XCTAssertThrowsError(try installer.installAndRelaunch(ready: UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: stagedAppURL,
            publishedAt: nil
        ))) { error in
            XCTAssertEqual(error as? UpdateInstallerError, .scriptLaunchFailed("zsh unavailable"))
        }
        XCTAssertFalse(didTerminate)
    }

    func testHelperThrowsWhenCurrentAppURLIsUnavailable() {
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { nil },
            processLauncher: RecordingProcessLauncher(),
            appTerminator: {}
        )

        XCTAssertThrowsError(try installer.installAndRelaunch(ready: UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: URL(fileURLWithPath: "/tmp/Nusto.app"),
            publishedAt: nil
        ))) { error in
            XCTAssertEqual(error as? UpdateInstallerError, .missingCurrentAppURL)
        }
    }
}

private final class RecordingProcessLauncher: UpdateInstallProcessLaunching {
    private(set) var launchedScriptURLs: [URL] = []
    var error: Error?

    func launch(scriptURL: URL) throws {
        launchedScriptURLs.append(scriptURL)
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

private extension Array {
    var single: Element? {
        count == 1 ? self[0] : nil
    }
}
