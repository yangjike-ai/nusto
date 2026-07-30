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
/// Settings is a plain NSWindow hosting `SettingsRoot`; all open-Settings
/// entry points (⌘, key monitor, Nusto → 设置… menu item, sidebar gear,
/// quota bar, remote status button) funnel through `show()`.
///
/// Why not a SwiftUI `Settings` scene: macOS 26 blocks programmatic opens
/// of it (`sendAction("showSettingsWindow:")` is claimed but no window
/// appears, and `SettingsLink` / `\.openSettings` only resolve inside a
/// live scene context, which nusto's AppKit-hosted windows are not part
/// of), while the system still opens/restores the scene itself — which
/// rendered as a blank window (see NustoMain.runAppKitApp). The app
/// therefore has no SwiftUI scene at all.
///
/// The window is kept alive across closes (hide, not release) so pane
/// selection and scroll state survive re-open, and the deep-link
/// notification (`.nustoOpenSettingsPane`) keeps working on an already-
/// created window. Cold-start deep links still land via
/// `SettingsDeepLink.pendingPane`, consumed by SettingsRoot on appear.
///
/// NB: `NSApp.delegate` IS our `AppDelegate` — there is no SwiftUI
/// delegate proxy — but dependencies are still handed over directly via
/// `configure` rather than looked up through the delegate cast.
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()

    private var window: NSWindow?
    private var appModel: AppModel?
    private var bgController: BackgroundController?

    /// Called once from `AppDelegate.applicationDidFinishLaunching`.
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
        // Window title, not the menu item: the menu keeps the macOS "…"
        // convention (menu.app.settings), the window itself does not.
        window.title = String(localized: "settings.window.title")
        window.contentView = NSHostingView(rootView: root)
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }
}
