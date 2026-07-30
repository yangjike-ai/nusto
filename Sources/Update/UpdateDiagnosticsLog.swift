import Foundation
import OSLog

/// Diagnostic logging for the update pipeline.
///
/// The update pipeline historically failed silently: install.zsh exits via
/// `|| exit 1` guards, the swap/completion CLI commands return bare exit
/// codes, and startup recovery collapses every anomaly into a single
/// "local state blocked" outcome. Every failure path now emits:
///   - an os_log entry (subsystem `app.nusto`, category `update`), visible
///     via `log show --predicate 'subsystem == "app.nusto"'`
///   - for install-time failures, a line in `<updatesRoot>/install.log`,
///     which survives across processes (app, zsh helper, CLI sub-commands).
enum UpdateDiagnosticsLog {
    static let logger = Logger(subsystem: "app.nusto", category: "update")

    /// Log an update-pipeline event that has no associated updates root.
    static func event(_ message: String) {
        logger.error("\(message, privacy: .public)")
    }

    /// Log an install/recovery event, mirroring it into
    /// `<root>/install.log` so the zsh helper and the app share one trail.
    static func install(_ message: String, root: URL) {
        logger.error("\(message, privacy: .public)")
        // Under XCTest the updates root is a fixture whose exact contents are
        // asserted byte-for-byte; keep diagnostics to os_log there.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return
        }
        appendLine(message, to: root.appendingPathComponent("install.log"))
    }

    private static func appendLine(_ message: String, to url: URL) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let descriptor = url.path.withCString {
            Darwin.open($0, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        }
        guard descriptor >= 0 else { return }
        defer { _ = Darwin.close(descriptor) }
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let written = Darwin.write(descriptor, base.advanced(by: offset), rawBuffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return
                }
                offset += written
            }
        }
    }
}
