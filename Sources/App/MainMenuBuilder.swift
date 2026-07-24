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
import Foundation

/// Builds the application's main menu (top-of-screen on macOS).
/// Construction happens once at launch in
/// `AppDelegate.applicationDidFinishLaunching` and is assigned to
/// `NSApp.mainMenu`. Items wired to `NustoMenuActions` selectors get
/// their target set explicitly by the AppDelegate; standard AppKit
/// selectors (`NSText.copy(_:)`, `NSWindow.performClose(_:)`, etc.)
/// keep `target = nil` so they flow through the responder chain.
///
/// NB: while the app was a SwiftUI `App`, macOS 26 replaced this menu
/// with SwiftUI's default Commands-derived menu (dropping File / Edit and
/// opening the inert Settings scene from 设置…). The app now runs pure
/// AppKit (see NustoMain.runAppKitApp), so this menu stays in charge.
@MainActor
enum MainMenuBuilder {
    static func build() -> NSMenu {
        let main = NSMenu()
        main.addItem(appMenuItem())
        main.addItem(fileMenuItem())
        main.addItem(editMenuItem())
        main.addItem(viewMenuItem())
        main.addItem(windowMenuItem())
        main.addItem(helpMenuItem())
        return main
    }

    // MARK: - App menu (first item, appears as "Nusto" in the bar)

    private static func appMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Nusto")

        menu.addItem(NSMenuItem(
            title: String(localized: "menu.app.about"),
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        ))
        menu.addItem(.separator())

        // macOS 26 blocks the legacy sendAction("showSettingsWindow:")
        // path for the SwiftUI Settings scene; the Settings window is
        // AppKit-managed (SettingsWindowController) instead.
        // Same pattern as ShortcutHandler.openSettings.
        let settings = NSMenuItem(
            title: String(localized: "menu.app.settings"),
            action: #selector(NustoMenuActions.showSettings(_:)),
            keyEquivalent: ","
        )
        settings.keyEquivalentModifierMask = [.command]
        menu.addItem(settings)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: String(localized: "menu.app.quit"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quit.keyEquivalentModifierMask = [.command]
        menu.addItem(quit)

        item.submenu = menu
        return item
    }

    // MARK: - File menu

    private static func fileMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: String(localized: "menu.file"))

        let newWindow = NSMenuItem(
            title: String(localized: "menu.file.newWindow"),
            action: #selector(NustoMenuActions.newWindow(_:)),
            keyEquivalent: "n"
        )
        newWindow.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(newWindow)

        let newPane = NSMenuItem(
            title: String(localized: "menu.file.newPane"),
            action: #selector(NustoMenuActions.newPane(_:)),
            keyEquivalent: "t"
        )
        newPane.keyEquivalentModifierMask = [.command]
        menu.addItem(newPane)

        menu.addItem(.separator())

        let splitRight = NSMenuItem(
            title: String(localized: "menu.file.splitRight"),
            action: #selector(NustoMenuActions.splitRight(_:)),
            keyEquivalent: "d"
        )
        splitRight.keyEquivalentModifierMask = [.command]
        menu.addItem(splitRight)

        let splitDown = NSMenuItem(
            title: String(localized: "menu.file.splitDown"),
            action: #selector(NustoMenuActions.splitDown(_:)),
            keyEquivalent: "d"
        )
        splitDown.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(splitDown)

        menu.addItem(.separator())

        let closePane = NSMenuItem(
            title: String(localized: "menu.file.closePane"),
            action: #selector(NustoMenuActions.closePane(_:)),
            keyEquivalent: "w"
        )
        closePane.keyEquivalentModifierMask = [.command]
        menu.addItem(closePane)

        let closeOther = NSMenuItem(
            title: String(localized: "menu.file.closeOtherPanes"),
            action: #selector(NustoMenuActions.closeOtherPanes(_:)),
            keyEquivalent: "w"
        )
        closeOther.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(closeOther)

        let closeAll = NSMenuItem(
            title: String(localized: "menu.file.closeAllPanes"),
            action: #selector(NustoMenuActions.closeAllPanes(_:)),
            keyEquivalent: ""
        )
        menu.addItem(closeAll)

        let closeWindow = NSMenuItem(
            title: String(localized: "menu.file.closeWindow"),
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        closeWindow.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(closeWindow)

        item.submenu = menu
        return item
    }

    // MARK: - Edit menu

    private static func editMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: String(localized: "menu.edit"))

        // Plan 3 §A.7: ⌘Z restores the most recently closed pane within
        // the 5s quarantine window. Lives at the top of Edit so the
        // standard macOS Undo position holds.
        let undoClose = NSMenuItem(
            title: String(localized: "menu.edit.undoClose"),
            action: #selector(NustoMenuActions.undoLastPaneClose(_:)),
            keyEquivalent: "z"
        )
        undoClose.keyEquivalentModifierMask = [.command]
        menu.addItem(undoClose)
        menu.addItem(.separator())

        let copy = NSMenuItem(
            title: String(localized: "menu.edit.copy"),
            action: #selector(NSText.copy(_:)),
            keyEquivalent: "c"
        )
        copy.keyEquivalentModifierMask = [.command]
        menu.addItem(copy)

        let paste = NSMenuItem(
            title: String(localized: "menu.edit.paste"),
            action: #selector(NSText.paste(_:)),
            keyEquivalent: "v"
        )
        paste.keyEquivalentModifierMask = [.command]
        menu.addItem(paste)

        let selectAll = NSMenuItem(
            title: String(localized: "menu.edit.selectAll"),
            action: #selector(NSText.selectAll(_:)),
            keyEquivalent: "a"
        )
        selectAll.keyEquivalentModifierMask = [.command]
        menu.addItem(selectAll)

        item.submenu = menu
        return item
    }

    // MARK: - View menu (placeholder)

    private static func viewMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: String(localized: "menu.view"))
        item.submenu = menu
        return item
    }

    // MARK: - Window menu (system-managed)

    private static func windowMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: String(localized: "menu.window"))

        let minimize = NSMenuItem(
            title: String(localized: "menu.window.minimize"),
            action: #selector(NSWindow.miniaturize(_:)),
            keyEquivalent: "m"
        )
        minimize.keyEquivalentModifierMask = [.command]
        menu.addItem(minimize)

        let zoom = NSMenuItem(
            title: String(localized: "menu.window.zoom"),
            action: #selector(NSWindow.performZoom(_:)),
            keyEquivalent: ""
        )
        menu.addItem(zoom)

        item.submenu = menu

        // Tell AppKit this is the Window menu so it auto-populates the
        // window list at the bottom. Deferred so NSApp finishes consuming
        // the mainMenu assignment before we tweak the windowsMenu pointer.
        DispatchQueue.main.async { NSApp.windowsMenu = menu }

        return item
    }

    // MARK: - Help menu

    private static func helpMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: String(localized: "menu.help"))
        item.submenu = menu

        // Tell AppKit this is the Help menu — it adds the search bar
        // automatically and indexes our other menu items so users can
        // search for "close" and find Close Pane.
        DispatchQueue.main.async { NSApp.helpMenu = menu }

        return item
    }
}
