// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import AppKit
import SwiftUI

/// Owns the Settings window.
///
/// Historically Settings was a SwiftUI `Settings` scene opened via
/// `NSApp.sendAction("showSettingsWindow:")`. macOS 26 blocks that path:
/// the action is claimed (returns true) but no window appears, and the
/// system log records a runtime fault — "Please use SettingsLink for
/// opening the Settings scene." `SettingsLink` / the `\.openSettings`
/// environment action only resolve inside a live SwiftUI *scene* context,
/// which nusto's AppKit-hosted windows are not part of, so neither entry
/// point is reachable from the menu bar or the ⌘, key monitor.
///
/// The deterministic fix: manage the window ourselves — a plain NSWindow
/// hosting `SettingsRoot`. All open-Settings entry points (⌘, shortcut,
/// Nusto → Settings… menu item, sidebar gear, quota bar, remote status
/// button) funnel through `show()`.
///
/// The window is kept alive across closes (hide, not release) so pane
/// selection and scroll state survive re-open, and the deep-link
/// notification (`.nustoOpenSettingsPane`) keeps working on an already-
/// created window. Cold-start deep links still land via
/// `SettingsDeepLink.pendingPane`, consumed by SettingsRoot on appear.
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()

    private var window: NSWindow?
    private var appModel: AppModel?
    private var bgController: BackgroundController?

    /// Called once from `AppDelegate.applicationDidFinishLaunching`.
    /// NB: `NSApp.delegate` is NOT our `AppDelegate` — with
    /// `@NSApplicationDelegateAdaptor` on macOS 26 it is SwiftUI's own
    /// proxy (`SwiftUI.AppDelegate`), so dependencies must be handed over
    /// directly rather than looked up through the delegate cast.
    func configure(appModel: AppModel, bgController: BackgroundController) {
        self.appModel = appModel
        self.bgController = bgController
    }

    func show() {
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        guard let appModel, let bgController else { return }

        let root = SettingsRoot()
            .environmentObject(appModel)
            .environmentObject(bgController)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "menu.app.settings")
        window.contentView = NSHostingView(rootView: root)
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }
}
