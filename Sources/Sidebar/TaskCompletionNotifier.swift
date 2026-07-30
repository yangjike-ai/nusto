// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import AppKit
import Foundation
import UserNotifications

/// Posts a desktop notification when an AI pane finishes a task while
/// nusto is in the background, and routes a click on that notification
/// back to the right pane.
///
/// Used as the alternative to the sidebar red-dot badge: when the user
/// is alt-tabbed away, they can't see the sidebar, so the notification
/// is the surfacing mechanism. The badge is suppressed in that case
/// (see `AppModel.handlePaneTaskFinished`).
@MainActor
final class TaskCompletionNotifier: NSObject, @preconcurrency UNUserNotificationCenterDelegate {
    /// Called when the user taps a notification. Receives the paneId
    /// that originated the notification. AppModel wires this up to
    /// activate the app, switch to the owning workspace, and focus
    /// the pane.
    var onTap: (UUID) -> Void = { _ in }

    func setup() {
        UNUserNotificationCenter.current().delegate = self
        // First launch triggers the system permission alert. If the
        // user denies, `add(_:)` calls will fail silently — banner +
        // badge just won't appear, no other harm.
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Build the UNNotificationRequest for this finish event. Pure (no I/O,
    /// no system calls) so it's testable. `titleOverride` / `bodyOverride`
    /// let the OSC 9 path supply program-supplied text instead of the
    /// default "Kind — task finished" + cwd shape.
    func makeRequest(paneId: UUID,
                     kind: AIKind?,
                     cwd: String?,
                     titleOverride: String?,
                     bodyOverride: String?,
                     identifierSuffix: String? = nil) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        if let titleOverride {
            content.title = titleOverride
        } else if let kind {
            content.title = "\(kind.displayName) — task finished"
        } else {
            content.title = "Notification"
        }
        if let bodyOverride {
            content.body = bodyOverride
        } else if let cwd, !cwd.isEmpty {
            content.body = displayPath(for: cwd)
        }
        content.userInfo = ["paneId": paneId.uuidString]
        content.sound = .default
        // Reuse the paneId as the request id so a second finish from
        // the same pane replaces the previous banner instead of
        // stacking — keeps Notification Center tidy.
        let identifier = identifierSuffix.map {
            "\(paneId.uuidString).\($0)"
        } ?? paneId.uuidString
        return UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil
        )
    }

    /// Post a "task finished" banner. `kind` and `cwd` are surfaced in
    /// the title/body so the user can tell which session pinged them
    /// without opening the app.
    func post(paneId: UUID,
              kind: AIKind?,
              cwd: String?,
              titleOverride: String? = nil,
              bodyOverride: String? = nil,
              identifierSuffix: String? = nil) {
        let req = makeRequest(paneId: paneId, kind: kind, cwd: cwd,
                              titleOverride: titleOverride,
                              bodyOverride: bodyOverride,
                              identifierSuffix: identifierSuffix)
        UNUserNotificationCenter.current().add(req) { _ in }
    }

    /// Tilde-substitute the home prefix for readability.
    private func displayPath(for cwd: String) -> String {
        let home = NSString(string: NSHomeDirectory()).expandingTildeInPath
        if cwd.hasPrefix(home) { return "~" + cwd.dropFirst(home.count) }
        return cwd
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// If we're already in the foreground when a banner fires (timing
    /// race between busy→idle and the user re-activating), still show
    /// the banner so the signal isn't dropped.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        if let s = info["paneId"] as? String, let id = UUID(uuidString: s) {
            Task { @MainActor in self.onTap(id) }
        }
        completionHandler()
    }
}
