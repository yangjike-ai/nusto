// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import CryptoKit
import Darwin
import Foundation

enum GrokHookInstallError: LocalizedError, Equatable {
    case foreignHookFile(String)
    case foreignScript(String)
    case symbolicLink(String)
    case activeInstance

    var errorDescription: String? {
        switch self {
        case .foreignHookFile(let path):
            "Refusing to overwrite a non-Nusto Grok hook at \(path)."
        case .foreignScript(let path):
            "Refusing to overwrite a non-Nusto script at \(path)."
        case .symbolicLink(let path):
            "Refusing to use a symbolic-link hook path at \(path)."
        case .activeInstance:
            "Another Nusto instance is already managing Grok Build hooks."
        }
    }
}

protocol GrokHookInstalling: AnyObject {
    var eventURL: URL { get }
    func install() throws
    func uninstall() throws
}

/// Installs Nusto's passive Grok lifecycle hooks in the effective
/// `$GROK_HOME/hooks` directory.
///
/// The hook owns one standalone JSON file and never edits Grok's
/// `config.toml` or imports the Claude compatibility hook. Its bridge writes
/// a deliberately small event envelope; raw hook stdin is never persisted.
final class GrokHookInstaller: GrokHookInstalling {
    private final class ManagementLockRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var heldPaths = Set<String>()

        func acquire(_ path: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return heldPaths.insert(path).inserted
        }

        func release(_ path: String) {
            lock.lock()
            heldPaths.remove(path)
            lock.unlock()
        }
    }

    private static let managementLockRegistry = ManagementLockRegistry()
    static let ownerKey = "_nustoOwned"
    static let ownerVersionKey = "_nustoOwnerVersion"
    static let ownerGenerationKey = "_nustoGeneration"
    static let ownerEventPathKey = "_nustoEventPath"
    static let ownerScriptPathKey = "_nustoScriptPath"
    static let ownerScriptHashKey = "_nustoScriptSHA256"
    static let ownerVersion = 1
    static let hookFileName = "nusto.json"
    static let scriptName = "nusto-grok-hook"
    static let lockFileName = "nusto-grok-hook.lock"
    static let eventFilePrefix = "grok-events-"
    static let trackedEvents = [
        "SessionStart",
        "UserPromptSubmit",
        "Stop",
        "StopFailure",
        "Notification",
        "SessionEnd",
    ]

    let grokHome: GrokHomeSelection
    let scriptDirectory: URL
    let runtimeDirectory: URL
    private let fileManager: FileManager
    private var lockFileDescriptor: Int32 = -1

    init(
        grokHome: GrokHomeSelection,
        scriptDirectory: URL? = nil,
        runtimeDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.grokHome = grokHome
        self.fileManager = fileManager
        let nustoConfig = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/nusto", isDirectory: true)
        self.scriptDirectory = scriptDirectory
            ?? nustoConfig.appendingPathComponent("bin", isDirectory: true)
        self.runtimeDirectory = runtimeDirectory
            ?? nustoConfig.appendingPathComponent("runtime", isDirectory: true)
    }

    var hookDirectory: URL {
        grokHome.url.appendingPathComponent("hooks", isDirectory: true)
    }

    var hookURL: URL {
        hookDirectory.appendingPathComponent(Self.hookFileName)
    }

    var scriptURL: URL {
        scriptDirectory.appendingPathComponent(Self.scriptName)
    }

    var eventURL: URL {
        runtimeDirectory.appendingPathComponent(
            "\(Self.eventFilePrefix)\(grokHome.generation.uuidString.lowercased()).jsonl"
        )
    }

    var lockURL: URL {
        runtimeDirectory.appendingPathComponent(Self.lockFileName)
    }

    var isInstalled: Bool {
        guard fileManager.fileExists(atPath: scriptURL.path),
              let data = try? Data(contentsOf: hookURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              owner(from: root) == currentOwner,
              let hooks = root["hooks"] as? [String: Any]
        else { return false }

        return Self.trackedEvents.allSatisfy { event in
            guard let groups = hooks[event] as? [[String: Any]] else { return false }
            return groups.contains { group in
                guard let handlers = group["hooks"] as? [[String: Any]] else { return false }
                return handlers.contains {
                    ($0["type"] as? String) == "command"
                        && ($0["command"] as? String)?.contains(Self.scriptName) == true
                }
            }
        }
    }

    func install() throws {
        try GrokHomeResolver.revalidate(grokHome, fileManager: fileManager)
        try validateInstallTargets()
        try acquireManagementLock()
        do {
            try GrokHomeResolver.revalidate(grokHome, fileManager: fileManager)
            try removeSupersededOwnedEventFile()
            try writeScript()
            try GrokHomeResolver.revalidate(grokHome, fileManager: fileManager)
            try writeHookFile()
        } catch {
            releaseManagementLock()
            throw error
        }
    }

    func uninstall() throws {
        defer { releaseManagementLock() }
        let ownsCurrentHook = hookOwner == currentOwner
        var firstError: Error?
        func attempt(_ body: () throws -> Void) {
            do {
                try body()
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        if ownsCurrentHook {
            attempt {
                try GrokHomeResolver.revalidate(grokHome, fileManager: fileManager)
                try fileManager.removeItem(at: hookURL)
            }
            // If hook removal failed, removing its exact managed command still
            // makes the leftover hook inert.
            if isManagedScript {
                attempt { try fileManager.removeItem(at: scriptURL) }
            }
        }
        if fileManager.fileExists(atPath: eventURL.path) {
            attempt { try fileManager.removeItem(at: eventURL) }
        }
        if let firstError { throw firstError }
    }

    private var isOwnedHookFile: Bool {
        hookOwner != nil
    }

    private var isManagedScript: Bool {
        guard let data = try? Data(contentsOf: scriptURL) else {
            return false
        }
        let digest = Self.sha256(data)
        if digest == Self.currentScriptHash { return true }
        guard let owner = hookOwner, owner.scriptPath == scriptURL.path else {
            return false
        }
        return digest == owner.scriptHash
    }

    private struct HookOwner: Equatable {
        let generation: UUID
        let eventPath: String
        let scriptPath: String
        let scriptHash: String
    }

    private var currentOwner: HookOwner {
        HookOwner(
            generation: grokHome.generation,
            eventPath: eventURL.path,
            scriptPath: scriptURL.path,
            scriptHash: Self.currentScriptHash
        )
    }

    private var hookOwner: HookOwner? {
        guard let data = try? Data(contentsOf: hookURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return owner(from: root)
    }

    private func owner(from root: [String: Any]) -> HookOwner? {
        guard root[Self.ownerKey] as? Bool == true,
              root[Self.ownerVersionKey] as? Int == Self.ownerVersion,
              let rawGeneration = root[Self.ownerGenerationKey] as? String,
              let generation = UUID(uuidString: rawGeneration),
              let eventPath = root[Self.ownerEventPathKey] as? String,
              let scriptPath = root[Self.ownerScriptPathKey] as? String,
              let scriptHash = root[Self.ownerScriptHashKey] as? String,
              scriptHash.range(
                  of: #"^[0-9a-f]{64}$"#,
                  options: .regularExpression
              ) != nil
        else { return nil }
        return HookOwner(
            generation: generation,
            eventPath: eventPath,
            scriptPath: scriptPath,
            scriptHash: scriptHash
        )
    }

    private func validateInstallTargets() throws {
        for candidate in [hookDirectory, hookURL, scriptURL] {
            if let values = try? candidate.resourceValues(
                forKeys: [.isSymbolicLinkKey]
            ), values.isSymbolicLink == true {
                throw GrokHookInstallError.symbolicLink(candidate.path)
            }
        }
        if fileManager.fileExists(atPath: hookURL.path), !isOwnedHookFile {
            throw GrokHookInstallError.foreignHookFile(hookURL.path)
        }
        if fileManager.fileExists(atPath: scriptURL.path), !isManagedScript {
            throw GrokHookInstallError.foreignScript(scriptURL.path)
        }
    }

    /// A crash can leave the previous Nusto generation's owned hook and event
    /// file behind. Remove only the exact event path referenced by that owned
    /// hook, and only when it is a regular non-symlink file in Nusto's runtime
    /// directory with the strict UUID filename shape.
    private func removeSupersededOwnedEventFile() throws {
        guard let previousOwner = hookOwner,
              previousOwner.eventPath != eventURL.path
        else { return }

        let candidate = URL(fileURLWithPath: previousOwner.eventPath)
        let expectedParent = runtimeDirectory.standardizedFileURL.path
        guard candidate.deletingLastPathComponent().standardizedFileURL.path
                == expectedParent,
              Self.isManagedEventFileName(candidate.lastPathComponent),
              let values = try? candidate.resourceValues(
                  forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
              ),
              values.isRegularFile == true,
              values.isSymbolicLink != true
        else { return }
        try fileManager.removeItem(at: candidate)
    }

    private func acquireManagementLock() throws {
        guard lockFileDescriptor < 0 else { return }
        try fileManager.createDirectory(
            at: runtimeDirectory,
            withIntermediateDirectories: true
        )
        try fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: runtimeDirectory.path
        )
        let descriptor = lockURL.path.withCString {
            Darwin.open($0, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        }
        guard descriptor >= 0 else {
            throw GrokHookInstallError.symbolicLink(lockURL.path)
        }
        guard Self.managementLockRegistry.acquire(lockURL.path) else {
            Darwin.close(descriptor)
            throw GrokHookInstallError.activeInstance
        }
        var lock = flock()
        lock.l_type = Int16(F_WRLCK)
        lock.l_whence = Int16(SEEK_SET)
        guard Darwin.fcntl(descriptor, F_SETLK, &lock) == 0 else {
            Self.managementLockRegistry.release(lockURL.path)
            Darwin.close(descriptor)
            throw GrokHookInstallError.activeInstance
        }
        lockFileDescriptor = descriptor
    }

    private func releaseManagementLock() {
        guard lockFileDescriptor >= 0 else { return }
        Darwin.close(lockFileDescriptor)
        lockFileDescriptor = -1
        Self.managementLockRegistry.release(lockURL.path)
    }

    private static func isManagedEventFileName(_ name: String) -> Bool {
        guard name.hasPrefix(eventFilePrefix), name.hasSuffix(".jsonl") else {
            return false
        }
        let start = name.index(name.startIndex, offsetBy: eventFilePrefix.count)
        let end = name.index(name.endIndex, offsetBy: -".jsonl".count)
        return UUID(uuidString: String(name[start..<end])) != nil
    }

    private func writeScript() throws {
        try fileManager.createDirectory(
            at: scriptDirectory,
            withIntermediateDirectories: true
        )
        try fileManager.createDirectory(
            at: runtimeDirectory,
            withIntermediateDirectories: true
        )
        try fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: runtimeDirectory.path
        )
        try Self.scriptBody.write(
            to: scriptURL,
            atomically: true,
            encoding: .utf8
        )
        try fileManager.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: scriptURL.path
        )
    }

    private func writeHookFile() throws {
        try fileManager.createDirectory(
            at: hookDirectory,
            withIntermediateDirectories: true
        )

        var hooks: [String: Any] = [:]
        for event in Self.trackedEvents {
            hooks[event] = [[
                "hooks": [[
                    "type": "command",
                    "command": Self.shellQuote(scriptURL.path),
                    "timeout": 2,
                    "env": [
                        "NUSTO_GROK_EVENT": event,
                        "NUSTO_GROK_EVENT_FILE": eventURL.path,
                        "NUSTO_GROK_RUNTIME_DIR": runtimeDirectory.path,
                    ],
                ]],
            ]]
        }
        let data = try JSONSerialization.data(
            withJSONObject: [
                Self.ownerKey: true,
                Self.ownerVersionKey: Self.ownerVersion,
                Self.ownerGenerationKey: grokHome.generation.uuidString.lowercased(),
                Self.ownerEventPathKey: eventURL.path,
                Self.ownerScriptPathKey: scriptURL.path,
                Self.ownerScriptHashKey: Self.currentScriptHash,
                "hooks": hooks,
            ],
            options: [.prettyPrinted, .sortedKeys]
        )
        try data.write(to: hookURL, options: .atomic)
        try fileManager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: hookURL.path
        )
    }

    deinit {
        releaseManagementLock()
    }

    private static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private static var currentScriptHash: String {
        sha256(Data(scriptBody.utf8))
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The bridge extracts only lifecycle identifiers. `lastAssistantMessage`,
    /// tool inputs, conversation content, error details and all other raw
    /// fields are discarded in-process and never reach disk.
    static let scriptBody = #"""
    #!/bin/zsh
    # nusto-grok-hook — managed by Nusto. Writes sanitized lifecycle metadata.
    set -u
    umask 077

    EVENT="${NUSTO_GROK_EVENT:-unknown}"
    EVENT_FILE="${NUSTO_GROK_EVENT_FILE:-}"
    RUNTIME_DIR="${NUSTO_GROK_RUNTIME_DIR:-}"
    case "$EVENT" in
        SessionStart|UserPromptSubmit|Stop|StopFailure|Notification|SessionEnd) ;;
        *) exit 0 ;;
    esac
    case "$EVENT_FILE" in
        /*) ;;
        *) exit 0 ;;
    esac
    case "$RUNTIME_DIR" in
        /*) ;;
        *) exit 0 ;;
    esac
    [ "${EVENT_FILE:h}" = "$RUNTIME_DIR" ] || exit 0
    printf '%s\n' "${EVENT_FILE:t}" \
        | /usr/bin/grep -Eq '^grok-events-[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\.jsonl$' \
        || exit 0
    # Bound memory use. If a payload is larger than this, parsing fails closed
    # and only runner-injected session identity can be emitted.
    INPUT=$(/usr/bin/head -c 1048576 2>/dev/null || true)

    extract_string() {
        local key value
        for key in "$@"; do
            value=$(printf '%s' "$INPUT" \
                | /usr/bin/plutil -extract "$key" raw -expect string -o - -- - 2>/dev/null) \
                || continue
            printf '%s' "$value" | /usr/bin/cut -c 1-512
            return 0
        done
        return 1
    }

    json_string() {
        /usr/bin/osascript -l JavaScript \
            -e 'function run(argv){ return JSON.stringify(String(argv[0] || "")); }' \
            -- "$1" 2>/dev/null
    }

    resolve_tty() {
        local pid=$$
        local depth=0
        while [ "$depth" -lt 8 ] && [ -n "$pid" ] && [ "$pid" != "1" ]; do
            local t
            t=$(/bin/ps -o tty= -p "$pid" 2>/dev/null | /usr/bin/tr -d ' \n' || true)
            case "$t" in
                ttys*) printf '/dev/%s' "$t"; return 0 ;;
            esac
            pid=$(/bin/ps -o ppid= -p "$pid" 2>/dev/null | /usr/bin/tr -d ' \n' || true)
            depth=$((depth + 1))
        done
        return 1
    }

    SESSION_ID=$(extract_string sessionId session_id || true)
    [ -z "$SESSION_ID" ] && SESSION_ID="${GROK_SESSION_ID:-}"
    SESSION_ID=$(printf '%s' "$SESSION_ID" | /usr/bin/cut -c 1-512)
    PROMPT_ID=$(extract_string promptId prompt_id || true)
    STOP_REASON=$(extract_string reason stopReason stop_reason || true)
    NOTIFICATION_TYPE=$(extract_string notificationType notification_type || true)
    EVENT_ID=$(extract_string eventId event_id || true)
    OCCURRED_AT=$(extract_string timestamp || true)
    TTY=$(resolve_tty || true)
    TS=$(/bin/date -u +%s)

    EVENT_JSON=$(json_string "$EVENT") || exit 0
    TTY_JSON=$(json_string "$TTY") || exit 0
    SESSION_JSON=$(json_string "$SESSION_ID") || exit 0
    PROMPT_JSON=$(json_string "$PROMPT_ID") || exit 0
    STOP_JSON=$(json_string "$STOP_REASON") || exit 0
    NOTIFICATION_JSON=$(json_string "$NOTIFICATION_TYPE") || exit 0
    EVENT_ID_JSON=$(json_string "$EVENT_ID") || exit 0
    OCCURRED_AT_JSON=$(json_string "$OCCURRED_AT") || exit 0

    [ -d "$RUNTIME_DIR" ] && [ ! -L "$RUNTIME_DIR" ] || exit 0
    /bin/chmod 700 "$RUNTIME_DIR" 2>/dev/null || true

    # Serialize append/rotation across overlapping hook invocations. A dead
    # writer leaves only a PID file; a later invocation can reclaim it after
    # verifying that PID is no longer alive.
    LOCK_DIR="${EVENT_FILE}.lock"
    LOCKED=0
    for _ in {1..20}; do
        if /bin/mkdir "$LOCK_DIR" 2>/dev/null; then
            printf '%s\n' "$$" > "$LOCK_DIR/pid" 2>/dev/null || exit 0
            LOCKED=1
            break
        fi
        OWNER=$(/bin/cat "$LOCK_DIR/pid" 2>/dev/null || true)
        case "$OWNER" in
            ''|*[!0-9]*) ;;
            *)
                if ! /bin/kill -0 "$OWNER" 2>/dev/null; then
                    /bin/rm -f "$LOCK_DIR/pid" 2>/dev/null || true
                    /bin/rmdir "$LOCK_DIR" 2>/dev/null || true
                fi
                ;;
        esac
        /bin/sleep 0.01
    done
    [ "$LOCKED" = "1" ] || exit 0
    trap '/bin/rm -f "$LOCK_DIR/pid" 2>/dev/null; /bin/rmdir "$LOCK_DIR" 2>/dev/null' EXIT HUP INT TERM

    if [ -e "$EVENT_FILE" ]; then
        [ -f "$EVENT_FILE" ] && [ ! -L "$EVENT_FILE" ] || exit 0
        LINKS=$(/usr/bin/stat -f%l "$EVENT_FILE" 2>/dev/null || printf '0')
        [ "$LINKS" = "1" ] || exit 0
        SIZE=$(/usr/bin/stat -f%z "$EVENT_FILE" 2>/dev/null || printf '0')
        if [ "$SIZE" -ge 4194304 ]; then
            ROTATED=$(/usr/bin/mktemp "$RUNTIME_DIR/.grok-events-rotate.XXXXXX") || exit 0
            /bin/chmod 600 "$ROTATED" 2>/dev/null || true
            /bin/mv -f "$ROTATED" "$EVENT_FILE" || exit 0
        fi
    fi
    printf '{"event":%s,"source":"grok","tty":%s,"session_id":%s,"prompt_id":%s,"stop_reason":%s,"notification_type":%s,"event_id":%s,"occurred_at":%s,"ts":%s}\n' \
        "$EVENT_JSON" "$TTY_JSON" "$SESSION_JSON" "$PROMPT_JSON" \
        "$STOP_JSON" "$NOTIFICATION_JSON" "$EVENT_ID_JSON" "$OCCURRED_AT_JSON" "$TS" \
        >> "$EVENT_FILE" || exit 0
    /bin/chmod 600 "$EVENT_FILE" 2>/dev/null || true
    exit 0
    """#
}
