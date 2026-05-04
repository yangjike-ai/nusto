import AppKit
import Foundation

enum UpdateInstallerError: LocalizedError, Equatable {
    case missingCurrentAppURL
    case missingStagedApp(URL)
    case scriptLaunchFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingCurrentAppURL:
            "Current app URL is not available."
        case .missingStagedApp(let url):
            "Staged update app is not available at \(url.path)."
        case .scriptLaunchFailed(let message):
            "Update installer helper could not be launched: \(message)"
        }
    }
}

enum InstallScriptBuilder {
    static func script(currentPID: Int32, currentAppURL: URL, backupAppURL: URL, stagedAppURL: URL) -> String {
        let current = shellQuote(currentAppURL.path)
        let staged = shellQuote(stagedAppURL.path)
        let backup = shellQuote(backupAppURL.path)

        return """
        #!/bin/zsh
        set -u
        did_backup=0

        while kill -0 \(currentPID) 2>/dev/null; do
          sleep 0.2
        done

        if ! [ -d \(staged) ]; then
          exit 1
        fi

        if [ -e \(backup) ] || [ -L \(backup) ]; then
          exit 1
        fi
        if [ -d \(current) ]; then
          if ! mv \(current) \(backup); then
            exit 1
          fi
          did_backup=1
        fi

        if ! mv \(staged) \(current); then
          if [ "$did_backup" -eq 1 ]; then
            if ! mv \(backup) \(current); then
              exit 1
            fi
          fi
          exit 1
        fi

        if ! open \(current); then
          exit 1
        fi

        if [ "$did_backup" -eq 1 ]; then
          if ! rm -rf \(backup); then
            exit 1
          fi
        fi
        """
    }

    static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}

protocol UpdateInstallProcessLaunching: AnyObject {
    func launch(scriptURL: URL) throws
}

final class ZshUpdateInstallProcessLauncher: UpdateInstallProcessLaunching {
    func launch(scriptURL: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [scriptURL.path]
        try process.run()
    }
}

final class HelperScriptUpdateInstaller: UpdateInstalling {
    private let currentAppURLProvider: () -> URL?
    private let processIDProvider: () -> Int32
    private let scriptDirectory: URL
    private let processLauncher: UpdateInstallProcessLaunching
    private let appTerminator: @MainActor () -> Void

    init(
        currentAppURLProvider: @escaping () -> URL? = { Bundle.main.bundleURL },
        processIDProvider: @escaping () -> Int32 = { ProcessInfo.processInfo.processIdentifier },
        scriptDirectory: URL = UpdateDirectories.defaultStagingDirectory(),
        processLauncher: UpdateInstallProcessLaunching = ZshUpdateInstallProcessLauncher(),
        appTerminator: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }
    ) {
        self.currentAppURLProvider = currentAppURLProvider
        self.processIDProvider = processIDProvider
        self.scriptDirectory = scriptDirectory
        self.processLauncher = processLauncher
        self.appTerminator = appTerminator
    }

    func installAndRelaunch(ready: UpdateReady) throws {
        guard let currentAppURL = currentAppURLProvider() else {
            throw UpdateInstallerError.missingCurrentAppURL
        }
        var isStagedDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: ready.stagedAppURL.path, isDirectory: &isStagedDirectory),
              isStagedDirectory.boolValue else {
            throw UpdateInstallerError.missingStagedApp(ready.stagedAppURL)
        }

        let currentPID = processIDProvider()
        let backupAppURL = backupAppURL(
            currentAppURL: currentAppURL,
            targetVersion: ready.targetVersion,
            currentPID: currentPID
        )
        try FileManager.default.createDirectory(at: scriptDirectory, withIntermediateDirectories: true)
        let scriptURL = scriptDirectory.appendingPathComponent(scriptFilename(for: ready.targetVersion))
        let script = InstallScriptBuilder.script(
            currentPID: currentPID,
            currentAppURL: currentAppURL,
            backupAppURL: backupAppURL,
            stagedAppURL: ready.stagedAppURL
        )
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        do {
            try processLauncher.launch(scriptURL: scriptURL)
        } catch {
            throw UpdateInstallerError.scriptLaunchFailed(error.localizedDescription)
        }

        appTerminator()
    }

    private func scriptFilename(for version: String) -> String {
        let sanitized = version.map { character in
            character.isASCIIAlphanumeric || character == "." || character == "-" || character == "_"
                ? character
                : "_"
        }
        let versionComponent = String(sanitized).isEmpty ? "unknown" : String(sanitized)
        return "install-\(versionComponent).zsh"
    }

    private func backupAppURL(currentAppURL: URL, targetVersion: String, currentPID: Int32) -> URL {
        let sanitizedVersion = targetVersion.map { character in
            character.isASCIIAlphanumeric || character == "." || character == "-" || character == "_"
                ? character
                : "_"
        }
        let versionComponent = String(sanitizedVersion).isEmpty ? "unknown" : String(sanitizedVersion)
        let suffix = "\(versionComponent)-\(currentPID)-\(UUID().uuidString)"
        return currentAppURL
            .deletingLastPathComponent()
            .appendingPathComponent("\(currentAppURL.lastPathComponent).backup-\(suffix)", isDirectory: true)
    }
}

private extension Character {
    var isASCIIAlphanumeric: Bool {
        guard unicodeScalars.count == 1,
              let value = unicodeScalars.first?.value else {
            return false
        }
        return (48...57).contains(value)
            || (65...90).contains(value)
            || (97...122).contains(value)
    }
}
