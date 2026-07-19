import AppKit
import Darwin
import Foundation

struct UpdateLockRetirementRequest: Equatable, Sendable {
    let root: URL
    let transactionID: UUID
    let token: UUID
    let helperPID: Int32
}

final class UpdateLockRetirementCommand {
    typealias Operation = @Sendable (UpdateLockRetirementRequest) async throws -> Void

    private let request: UpdateLockRetirementRequest
    private let operation: Operation

    init(
        request: UpdateLockRetirementRequest,
        operation: @escaping Operation = { request in
            try await UpdateLockRetirementCommand.perform(request)
        }
    ) {
        self.request = request
        self.operation = operation
    }

    func run() -> Int32 {
        let semaphore = DispatchSemaphore(value: 0)
        let result = LockRetirementCommandResult()
        let request = request
        let operation = operation
        Task.detached {
            do {
                try await operation(request)
                result.store(0)
            } catch {
                result.store(1)
            }
            semaphore.signal()
        }
        semaphore.wait()
        return result.value
    }

    private static func perform(_ request: UpdateLockRetirementRequest) async throws {
        guard let identity = UpdateProcessIdentity.current() else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        let coordinator = try UpdateTransactionCoordinator(
            root: request.root,
            ownerIdentity: identity,
            identityChecker: LockRetirementProcessIdentityChecker()
        )
        _ = try await coordinator.retireInstallingLock(
            transactionID: request.transactionID,
            token: request.token,
            helperPID: request.helperPID
        )
    }
}

private final class LockRetirementCommandResult: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Int32 = 1

    var value: Int32 { lock.withLock { storedValue } }

    func store(_ value: Int32) {
        lock.withLock { storedValue = value }
    }
}

private struct LockRetirementProcessIdentityChecker: UpdateProcessIdentityChecking {
    func status(for pid: Int32) -> UpdateProcessStatus {
        guard pid > 0 else { return .unknown }
        if let identity = UpdateProcessIdentity.lookup(pid: pid) {
            return .live(identity)
        }
        errno = 0
        if Darwin.kill(pid, 0) == 0 || errno == EPERM {
            return .unknown
        }
        return errno == ESRCH ? .absent : .unknown
    }
}

enum UpdateInstallerError: LocalizedError, Equatable {
    case missingCurrentAppURL
    case missingStagedApp(URL)
    case scriptLaunchFailed(String)
    case installStateUncertain(String)

    var errorDescription: String? {
        switch self {
        case .missingCurrentAppURL:
            "Current app URL is not available."
        case .missingStagedApp(let url):
            "Staged update app is not available at \(url.path)."
        case .scriptLaunchFailed(let message):
            "Update installer helper could not be launched: \(message)"
        case .installStateUncertain(let message):
            "Update installer state could not be safely retried: \(message)"
        }
    }
}

struct InstallScriptParentIdentityAssertions: Sendable {
    let currentRootURL: URL
    let currentRootIdentity: UpdateFilesystemIdentity
    let currentParentURL: URL
    let currentParentIdentity: UpdateFilesystemIdentity
    let updatesRootURL: URL
    let updatesRootIdentity: UpdateFilesystemIdentity
    let stagingParentURL: URL
    let stagingParentIdentity: UpdateFilesystemIdentity
}

enum InstallScriptBuilder {
    static func script(
        currentPID: Int32,
        currentAppURL: URL,
        backupAppURL: URL,
        context: UpdateReadyInstallContext,
        token: UUID,
        lockRetirementDestination: String,
        openExecutableURL: URL = URL(fileURLWithPath: "/usr/bin/open"),
        moveExecutableURL: URL = URL(fileURLWithPath: "/bin/mv"),
        retirementExecutableURL: URL? = nil,
        parentIdentityAssertions: InstallScriptParentIdentityAssertions? = nil
    ) -> String {
        let manifest = context.manifest
        let current = shellQuote(currentAppURL.path)
        let backup = shellQuote(backupAppURL.path)
        let transactionRoot = shellQuote(manifest.downloadRoot.path)
        let archive = shellQuote(manifest.archiveURL.path)
        let staging = shellQuote(manifest.stagingRoot.path)
        let staged = shellQuote(
            manifest.stagingRoot.appendingPathComponent("Nusto.app", isDirectory: true).path
        )
        let script = shellQuote(manifest.installerScriptURL.path)
        let canonicalManifest = shellQuote(context.canonicalManifestURL.path)
        let canonicalLock = shellQuote(
            context.canonicalManifestURL.deletingLastPathComponent().path
        )
        let candidateJournal = shellQuote(context.candidateJournalURL.path)
        let updatesRoot = shellQuote(
            context.canonicalManifestURL.deletingLastPathComponent()
                .deletingLastPathComponent().path
        )
        let retiredLock = shellQuote(
            context.canonicalManifestURL.deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent(lockRetirementDestination, isDirectory: true).path
        )
        let retiredManifest = shellQuote(
            context.canonicalManifestURL.deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent(lockRetirementDestination, isDirectory: true)
                .appendingPathComponent("manifest.json").path
        )
        let openExecutable = shellQuote(openExecutableURL.path)
        let moveExecutable = shellQuote(moveExecutableURL.path)
        let retirementExecutable = shellQuote(
            (retirementExecutableURL ?? currentAppURL
                .appendingPathComponent("Contents/MacOS/Nusto")).path
        )
        let expectedCandidateIdentity = context.candidateJournalIdentity.map {
            "\($0.device):\($0.inode)"
        } ?? "absent"
        let parentAssertionBody: String
        if let parentIdentityAssertions {
            let currentParentTraversal = shellQuote(
                parentIdentityAssertions.currentParentURL.path + "/.."
            )
            let stagingParentTraversal = shellQuote(
                parentIdentityAssertions.stagingParentURL.path + "/.."
            )
            parentAssertionBody = """
              require_directory_identity \(shellQuote(parentIdentityAssertions.currentRootURL.path)) '\(parentIdentityAssertions.currentRootIdentity.device):\(parentIdentityAssertions.currentRootIdentity.inode)' || return 1
              require_directory_identity \(shellQuote(parentIdentityAssertions.currentParentURL.path)) '\(parentIdentityAssertions.currentParentIdentity.device):\(parentIdentityAssertions.currentParentIdentity.inode)' || return 1
              require_directory_identity \(currentParentTraversal) '\(parentIdentityAssertions.currentRootIdentity.device):\(parentIdentityAssertions.currentRootIdentity.inode)' || return 1
              require_directory_identity \(shellQuote(parentIdentityAssertions.updatesRootURL.path)) '\(parentIdentityAssertions.updatesRootIdentity.device):\(parentIdentityAssertions.updatesRootIdentity.inode)' || return 1
              require_directory_identity \(shellQuote(parentIdentityAssertions.stagingParentURL.path)) '\(parentIdentityAssertions.stagingParentIdentity.device):\(parentIdentityAssertions.stagingParentIdentity.inode)' || return 1
              require_directory_identity \(stagingParentTraversal) '\(parentIdentityAssertions.updatesRootIdentity.device):\(parentIdentityAssertions.updatesRootIdentity.inode)' || return 1
              return 0
            """
        } else {
            parentAssertionBody = "  return 0"
        }

        return """
        #!/bin/zsh
        set -u

        identity() {
          /usr/bin/stat -f '%d:%i' -- "$1" 2>/dev/null
        }

        kind() {
          /usr/bin/stat -f '%HT' -- "$1" 2>/dev/null
        }

        manifest_value() {
          /usr/bin/plutil -extract "$1" raw -o - \(canonicalManifest) 2>/dev/null
        }

        require_directory_identity() {
          local path="$1"
          local expected="$2"
          [[ ! -L "$path" ]] || return 1
          [[ "$(kind "$path")" == "Directory" ]] || return 1
          [[ "$(identity "$path")" == "$expected" ]] || return 1
          [[ ! -L "$path" ]] || return 1
        }

        require_evidence_parent_identities() {
        \(parentAssertionBody)
        }

        restore_old_app() {
          require_evidence_parent_identities || return 1
          if [[ -e \(current) || -L \(current) ]]; then
            require_directory_identity \(current) "$staged_identity" || return 1
            [[ ! -e \(staged) && ! -L \(staged) ]] || return 1
            require_evidence_parent_identities || return 1
            \(moveExecutable) -- \(current) \(staged) || return 1
          fi
          require_directory_identity \(backup) "$current_identity" || return 1
          [[ ! -e \(current) && ! -L \(current) ]] || return 1
          require_evidence_parent_identities || return 1
          \(moveExecutable) -- \(backup) \(current) || return 1
          require_directory_identity \(current) "$current_identity" || return 1
        }

        while kill -0 \(currentPID) 2>/dev/null; do
          sleep 0.2
        done

        expected_lock_identity='\(context.canonicalLockIdentity.device):\(context.canonicalLockIdentity.inode)'
        [[ ! -L \(canonicalLock) ]] || exit 1
        [[ "$(kind \(canonicalLock))" == "Directory" ]] || exit 1
        [[ "$(identity \(canonicalLock))" == "$expected_lock_identity" ]] || exit 1
        [[ ! -L \(canonicalManifest) ]] || exit 1
        [[ "$(kind \(canonicalManifest))" == "Regular File" ]] || exit 1
        manifest_identity="$(identity \(canonicalManifest))" || exit 1
        [[ -n "$manifest_identity" ]] || exit 1
        [[ "$(manifest_value transactionID)" == '\(manifest.transactionID.uuidString)' ]] || exit 1
        [[ "$(manifest_value phase)" == 'installing' ]] || exit 1
        [[ "$(manifest_value installHandoffToken)" == '\(token.uuidString)' ]] || exit 1
        [[ "$(manifest_value owner.pid)" == "$$" ]] || exit 1
        [[ "$(manifest_value downloadRoot)" == '\(manifest.downloadRoot.absoluteString)' ]] || exit 1
        [[ "$(manifest_value archiveURL)" == '\(manifest.archiveURL.absoluteString)' ]] || exit 1
        [[ "$(manifest_value stagingRoot)" == '\(manifest.stagingRoot.absoluteString)' ]] || exit 1
        [[ "$(manifest_value installerScriptURL)" == '\(manifest.installerScriptURL.absoluteString)' ]] || exit 1
        [[ "$(manifest_value installUpdatesRootIdentity.device):$(manifest_value installUpdatesRootIdentity.inode)" == '\(context.updatesRootIdentity.device):\(context.updatesRootIdentity.inode)' ]] || exit 1
        [[ "$(manifest_value installCanonicalLockIdentity.device):$(manifest_value installCanonicalLockIdentity.inode)" == "$expected_lock_identity" ]] || exit 1
        [[ "$(manifest_value installLockRetirementDestination)" == '\(lockRetirementDestination)' ]] || exit 1
        root_identity="$(manifest_value transactionRootIdentity.device):$(manifest_value transactionRootIdentity.inode)" || exit 1
        staging_identity="$(manifest_value stagingRootIdentity.device):$(manifest_value stagingRootIdentity.inode)" || exit 1
        staged_identity="$(manifest_value stagedAppIdentity.device):$(manifest_value stagedAppIdentity.inode)" || exit 1
        script_identity="$(manifest_value installerScriptIdentity.device):$(manifest_value installerScriptIdentity.inode)" || exit 1
        retired_records="$(/usr/bin/plutil -extract retiredLockRecords json -o - \(canonicalManifest) 2>/dev/null)" || exit 1
        carried_quarantine="$(manifest_value hasCarriedQuarantineRecords)" || exit 1
        [[ "$carried_quarantine" == 'true' || "$carried_quarantine" == 'false' ]] || exit 1

        [[ "$(identity \(canonicalManifest))" == "$manifest_identity" ]] || exit 1
        [[ "$(identity \(canonicalLock))" == "$expected_lock_identity" ]] || exit 1
        require_directory_identity \(transactionRoot) "$root_identity" || exit 1
        require_directory_identity \(staging) "$staging_identity" || exit 1
        require_directory_identity \(staged) "$staged_identity" || exit 1
        [[ ! -L \(script) ]] || exit 1
        [[ "$(kind \(script))" == "Regular File" ]] || exit 1
        [[ "$(identity \(script))" == "$script_identity" ]] || exit 1

        require_evidence_parent_identities || exit 1
        current_identity="$(identity \(current))" || exit 1
        require_directory_identity \(current) "$current_identity" || exit 1
        if [[ -e \(backup) || -L \(backup) ]]; then
          exit 1
        fi
        require_evidence_parent_identities || exit 1
        \(moveExecutable) -- \(current) \(backup) || exit 1
        require_directory_identity \(backup) "$current_identity" || exit 1

        require_evidence_parent_identities || { restore_old_app || exit 1; exit 1; }
        if ! \(moveExecutable) -- \(staged) \(current); then
          restore_old_app || exit 1
          exit 1
        fi
        require_directory_identity \(current) "$staged_identity" || {
          restore_old_app || exit 1
          exit 1
        }

        require_evidence_parent_identities || { restore_old_app || exit 1; exit 1; }
        if ! \(openExecutable) \(current); then
          restore_old_app || exit 1
          exit 1
        fi

        require_directory_identity \(backup) "$current_identity" || exit 1
        require_evidence_parent_identities || exit 1
        /bin/rm -rf -- \(backup) || exit 1
        if [[ -e \(archive) || -L \(archive) ]]; then
          [[ ! -L \(archive) && "$(kind \(archive))" == 'Regular File' ]] || exit 1
          /bin/rm -f -- \(archive) || exit 1
        fi
        /bin/rmdir -- \(staging) || exit 1
        [[ "$(identity \(script))" == "$script_identity" ]] || exit 1
        /bin/rm -f -- \(script) || exit 1
        /bin/rmdir -- \(transactionRoot) || exit 1

        preserve_lock=\(context.hasUnresolvedCandidateRecords ? 1 : 0)
        [[ "$carried_quarantine" == 'false' ]] || preserve_lock=1
        [[ "$retired_records" == '[]' ]] || preserve_lock=1
        if [[ '\(expectedCandidateIdentity)' == 'absent' ]]; then
          [[ ! -e \(candidateJournal) && ! -L \(candidateJournal) ]] || preserve_lock=1
        else
          if [[ -L \(candidateJournal) || "$(kind \(candidateJournal))" != 'Regular File' || "$(identity \(candidateJournal))" != '\(expectedCandidateIdentity)' ]]; then
            preserve_lock=1
          elif [[ "$(/usr/bin/plutil -extract records json -o - \(candidateJournal) 2>/dev/null)" != '[]' ]]; then
            preserve_lock=1
          fi
        fi

        if [[ "$preserve_lock" -eq 0 ]]; then
          [[ "$(identity \(canonicalLock))" == "$expected_lock_identity" ]] || exit 1
          [[ "$(identity \(canonicalManifest))" == "$manifest_identity" ]] || exit 1
          lock_entries=(\(canonicalLock)/*(DN))
          [[ "${#lock_entries[@]}" -eq 1 && "${lock_entries[1]}" == \(canonicalManifest) ]] || exit 1
          print -rn -- '\(token.uuidString)' | \(retirementExecutable) --internal-retire-update-lock \(updatesRoot) '\(manifest.transactionID.uuidString)' "$$" || exit 1
          [[ ! -e \(canonicalLock) && ! -L \(canonicalLock) ]] || exit 1
          require_directory_identity \(retiredLock) "$expected_lock_identity" || exit 1
          [[ ! -L \(retiredManifest) && "$(kind \(retiredManifest))" == 'Regular File' ]] || exit 1
          [[ "$(identity \(retiredManifest))" == "$manifest_identity" ]] || exit 1
        fi
        """
    }

    static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}

protocol UpdateInstallProcessLaunching: AnyObject {
    func launch(scriptURL: URL) throws -> any LaunchedUpdateHelper
}

protocol LaunchedUpdateHelper: AnyObject {
    var identity: UpdateProcessIdentity { get }
    func terminate()
    func waitUntilExit()
}

protocol UpdateInstallProcessRunning: AnyObject {
    var executableURL: URL? { get set }
    var arguments: [String]? { get set }
    var processIdentifier: Int32 { get }
    func run() throws
    func terminate()
    func waitUntilExit()
}

extension Process: UpdateInstallProcessRunning {}

final class ZshUpdateInstallProcessLauncher: UpdateInstallProcessLaunching {
    private let processFactory: () -> any UpdateInstallProcessRunning
    private let identityLookup: (Int32) -> UpdateProcessIdentity?

    init(
        processFactory: @escaping () -> any UpdateInstallProcessRunning = { Process() },
        identityLookup: @escaping (Int32) -> UpdateProcessIdentity? = UpdateProcessIdentity.lookup
    ) {
        self.processFactory = processFactory
        self.identityLookup = identityLookup
    }

    func launch(scriptURL: URL) throws -> any LaunchedUpdateHelper {
        let process = processFactory()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [scriptURL.path]
        try process.run()
        guard let identity = identityLookup(process.processIdentifier) else {
            process.terminate()
            process.waitUntilExit()
            throw UpdateInstallerError.scriptLaunchFailed("helper process identity is unavailable")
        }
        return ProcessLaunchedUpdateHelper(process: process, identity: identity)
    }
}

private final class ProcessLaunchedUpdateHelper: LaunchedUpdateHelper {
    let identity: UpdateProcessIdentity
    private let process: any UpdateInstallProcessRunning

    init(process: any UpdateInstallProcessRunning, identity: UpdateProcessIdentity) {
        self.process = process
        self.identity = identity
    }

    func terminate() {
        process.terminate()
    }

    func waitUntilExit() {
        process.waitUntilExit()
    }
}

struct UpdateInstallerScriptSystemCalls: @unchecked Sendable {
    var fchmod: (Int32, mode_t) -> Int32
    var write: (Int32, UnsafeRawPointer?, Int) -> Int
    var fsync: (Int32) -> Int32
    var fstat: (Int32, UnsafeMutablePointer<stat>) -> Int32
    var fstatat: (Int32, UnsafePointer<CChar>, UnsafeMutablePointer<stat>, Int32) -> Int32
    var unlinkat: (Int32, UnsafePointer<CChar>, Int32) -> Int32

    static let live = UpdateInstallerScriptSystemCalls(
        fchmod: { Darwin.fchmod($0, $1) },
        write: { Darwin.write($0, $1, $2) },
        fsync: { Darwin.fsync($0) },
        fstat: { Darwin.fstat($0, $1) },
        fstatat: { Darwin.fstatat($0, $1, $2, $3) },
        unlinkat: { Darwin.unlinkat($0, $1, $2) }
    )
}

struct UpdateInstallerScriptDescriptors: Sendable {
    let root: Int32
    let script: Int32
    let transactionRootIdentity: UpdateFilesystemIdentity
}

final class HelperScriptUpdateInstaller: UpdateInstalling {
    private let currentAppURLProvider: () -> URL?
    private let processIDProvider: () -> Int32
    private let processLauncher: UpdateInstallProcessLaunching
    private let appTerminator: @MainActor () -> Void
    private let scriptSystemCalls: UpdateInstallerScriptSystemCalls
    private let openExecutableURL: URL
    private let moveExecutableURL: URL
    private let parentIdentityAssertionsProvider: (
        UpdateReadyInstallContext
    ) -> InstallScriptParentIdentityAssertions?

    init(
        currentAppURLProvider: @escaping () -> URL? = { Bundle.main.bundleURL },
        processIDProvider: @escaping () -> Int32 = { ProcessInfo.processInfo.processIdentifier },
        processLauncher: UpdateInstallProcessLaunching = ZshUpdateInstallProcessLauncher(),
        appTerminator: @escaping @MainActor () -> Void = { NSApp.terminate(nil) },
        scriptSystemCalls: UpdateInstallerScriptSystemCalls = .live,
        openExecutableURL: URL = URL(fileURLWithPath: "/usr/bin/open"),
        moveExecutableURL: URL = URL(fileURLWithPath: "/bin/mv"),
        parentIdentityAssertionsProvider: @escaping (
            UpdateReadyInstallContext
        ) -> InstallScriptParentIdentityAssertions? = { _ in nil }
    ) {
        self.currentAppURLProvider = currentAppURLProvider
        self.processIDProvider = processIDProvider
        self.processLauncher = processLauncher
        self.appTerminator = appTerminator
        self.scriptSystemCalls = scriptSystemCalls
        self.openExecutableURL = openExecutableURL
        self.moveExecutableURL = moveExecutableURL
        self.parentIdentityAssertionsProvider = parentIdentityAssertionsProvider
    }

    func installAndRelaunch(
        ready: UpdateReady,
        lease: UpdateTransactionLease
    ) async throws {
        guard let currentAppURL = currentAppURLProvider() else {
            throw UpdateInstallerError.missingCurrentAppURL
        }
        let context: UpdateReadyInstallContext
        do {
            context = try await lease.readyInstallContext()
        } catch {
            throw UpdateInstallerError.scriptLaunchFailed(error.localizedDescription)
        }
        let manifest = context.manifest
        let expectedStagedAppURL = manifest.stagingRoot
            .appendingPathComponent("Nusto.app", isDirectory: true)
            .standardizedFileURL
        guard manifest.targetVersion == ready.targetVersion,
              ready.stagedAppURL.standardizedFileURL == expectedStagedAppURL,
              manifest.installerScriptURL.deletingLastPathComponent().standardizedFileURL
                == manifest.downloadRoot.standardizedFileURL,
              manifest.installerScriptURL.lastPathComponent == "install.zsh" else {
            throw UpdateInstallerError.scriptLaunchFailed("ready transaction did not match installer paths")
        }
        guard let stagingIdentity = directoryIdentity(at: manifest.stagingRoot),
              let stagedAppIdentity = directoryIdentity(at: ready.stagedAppURL) else {
            throw UpdateInstallerError.missingStagedApp(ready.stagedAppURL)
        }

        let currentPID = processIDProvider()
        let backupAppURL = backupAppURL(
            currentAppURL: currentAppURL,
            targetVersion: ready.targetVersion,
            currentPID: currentPID
        )
        let token = UUID()
        let lockRetirementDestination = ".transaction-retired-\(UUID().uuidString)"
        let createdScript: CreatedInstallerScript
        do {
            let script = InstallScriptBuilder.script(
                currentPID: currentPID,
                currentAppURL: currentAppURL,
                backupAppURL: backupAppURL,
                context: context,
                token: token,
                lockRetirementDestination: lockRetirementDestination,
                openExecutableURL: openExecutableURL,
                moveExecutableURL: moveExecutableURL,
                parentIdentityAssertions: parentIdentityAssertionsProvider(context)
            )
            createdScript = try await createExclusiveScript(
                at: manifest.installerScriptURL,
                manifest: manifest,
                lease: lease,
                script: script
            )
        } catch let error as UpdateInstallerError {
            throw error
        } catch {
            throw UpdateInstallerError.scriptLaunchFailed(error.localizedDescription)
        }

        let helper: any LaunchedUpdateHelper
        do {
            helper = try processLauncher.launch(scriptURL: manifest.installerScriptURL)
        } catch {
            try await removeRetryableScript(
                createdScript.scriptIdentity,
                lease: lease,
                originalError: error
            )
            throw UpdateInstallerError.scriptLaunchFailed(error.localizedDescription)
        }

        do {
            try await lease.handoffForInstall(
                to: helper.identity,
                token: token,
                transactionRootIdentity: createdScript.transactionRootIdentity,
                stagingRootIdentity: stagingIdentity,
                stagedAppIdentity: stagedAppIdentity,
                installerScriptIdentity: createdScript.scriptIdentity,
                updatesRootIdentity: context.updatesRootIdentity,
                canonicalLockIdentity: context.canonicalLockIdentity,
                lockRetirementDestination: lockRetirementDestination
            )
        } catch {
            helper.terminate()
            helper.waitUntilExit()
            try await removeRetryableScript(
                createdScript.scriptIdentity,
                lease: lease,
                originalError: error
            )
            throw UpdateInstallerError.scriptLaunchFailed(error.localizedDescription)
        }

        appTerminator()
    }

    private func removeRetryableScript(
        _ identity: UpdateFilesystemIdentity,
        lease: UpdateTransactionLease,
        originalError: Error
    ) async throws {
        do {
            try await lease.removeInstallerScriptIfStillReady(identity: identity)
        } catch {
            throw UpdateInstallerError.installStateUncertain(
                "\(originalError.localizedDescription); cleanup: \(error.localizedDescription)"
            )
        }
    }

    private func createExclusiveScript(
        at scriptURL: URL,
        manifest: UpdateTransactionManifest,
        lease: UpdateTransactionLease,
        script: String
    ) async throws -> CreatedInstallerScript {
        guard scriptURL.standardizedFileURL == manifest.installerScriptURL.standardizedFileURL else {
            throw UpdateInstallerError.scriptLaunchFailed("installer script path changed")
        }
        guard let ownership = manifest.quarantineRecords.first(where: {
            $0.originalRelativeName == manifest.transactionID.uuidString
        }), ownership.device != 0, ownership.inode != 0 else {
            throw UpdateInstallerError.scriptLaunchFailed("transaction ownership record is missing")
        }
        let rootDescriptor = manifest.downloadRoot.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard rootDescriptor >= 0 else {
            throw POSIXInstallerFailure(code: errno)
        }
        defer { _ = Darwin.close(rootDescriptor) }
        let rootIdentity = try descriptorIdentity(
            rootDescriptor,
            systemCalls: scriptSystemCalls
        )
        guard rootIdentity.device == ownership.device,
              rootIdentity.inode == ownership.inode else {
            throw UpdateInstallerError.scriptLaunchFailed("transaction root identity changed")
        }
        let scriptDescriptor = "install.zsh".withCString {
            Darwin.openat(
                rootDescriptor,
                $0,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR | S_IXUSR
            )
        }
        guard scriptDescriptor >= 0 else {
            throw POSIXInstallerFailure(code: errno)
        }
        defer { _ = Darwin.close(scriptDescriptor) }
        do {
            guard scriptSystemCalls.fchmod(scriptDescriptor, S_IRWXU) == 0 else {
                throw POSIXInstallerFailure(code: errno)
            }
            let data = Data(script.utf8)
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let count = scriptSystemCalls.write(
                        scriptDescriptor,
                        bytes.baseAddress!.advanced(by: offset),
                        bytes.count - offset
                    )
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw POSIXInstallerFailure(code: errno)
                    }
                    if count == 0 {
                        throw POSIXInstallerFailure(code: EIO)
                    }
                    offset += count
                }
            }
            guard scriptSystemCalls.fsync(scriptDescriptor) == 0,
                  scriptSystemCalls.fsync(rootDescriptor) == 0 else {
                throw POSIXInstallerFailure(code: errno)
            }
            let scriptIdentity = try descriptorIdentity(
                scriptDescriptor,
                systemCalls: scriptSystemCalls
            )
            let finalRootIdentity = try descriptorIdentity(
                rootDescriptor,
                systemCalls: scriptSystemCalls
            )
            guard finalRootIdentity == rootIdentity else {
                throw UpdateInstallerError.scriptLaunchFailed(
                    "transaction root identity changed during script creation"
                )
            }
            return CreatedInstallerScript(
                scriptIdentity: scriptIdentity,
                transactionRootIdentity: finalRootIdentity
            )
        } catch {
            let primaryError = error
            do {
                let cleanupRootIdentity = try descriptorIdentity(
                    rootDescriptor,
                    systemCalls: scriptSystemCalls
                )
                let cleanupScriptIdentity = try descriptorIdentity(
                    scriptDescriptor,
                    systemCalls: scriptSystemCalls
                )
                guard cleanupRootIdentity == rootIdentity else {
                    throw UpdateInstallerError.scriptLaunchFailed(
                        "transaction root identity changed before script cleanup"
                    )
                }
                try await lease.removeInstallerScriptIfStillReady(
                    identity: cleanupScriptIdentity,
                    descriptors: UpdateInstallerScriptDescriptors(
                        root: rootDescriptor,
                        script: scriptDescriptor,
                        transactionRootIdentity: cleanupRootIdentity
                    ),
                    systemCalls: scriptSystemCalls
                )
            } catch {
                throw UpdateInstallerError.installStateUncertain(
                    "\(primaryError.localizedDescription); cleanup: \(error.localizedDescription)"
                )
            }
            throw primaryError
        }
    }

    private func directoryIdentity(at url: URL) -> UpdateFilesystemIdentity? {
        var info = stat()
        guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR else {
            return nil
        }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }

    private func descriptorIdentity(
        _ descriptor: Int32,
        systemCalls: UpdateInstallerScriptSystemCalls
    ) throws -> UpdateFilesystemIdentity {
        var info = stat()
        guard systemCalls.fstat(descriptor, &info) == 0 else {
            throw POSIXInstallerFailure(code: errno)
        }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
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

private struct CreatedInstallerScript {
    let scriptIdentity: UpdateFilesystemIdentity
    let transactionRootIdentity: UpdateFilesystemIdentity
}

private struct POSIXInstallerFailure: LocalizedError {
    let code: Int32
    var errorDescription: String? { String(cString: strerror(code)) }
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
