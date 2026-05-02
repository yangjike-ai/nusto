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

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appModel = AppModel()
    private(set) lazy var bgController = BackgroundController(settings: appModel.settings)
    private(set) lazy var shortcutHandler = ShortcutHandler(appModel: appModel)
    private var windowControllers: [MainWindowController] = []
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        installKeyMonitor()
        spawnWindow()
    }

    func spawnWindow() {
        let controller = MainWindowController(appModel: appModel, bgController: bgController)
        controller.showWindow(nil)
        windowControllers.append(controller)
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        appModel.saveState()
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            for binding in ShortcutDefinitions.all where event.matches(binding) {
                self.shortcutHandler.handle(binding.action)
                return nil
            }
            return event
        }
    }
}

private extension NSEvent {
    func matches(_ binding: ShortcutBinding) -> Bool {
        let mods = modifierFlags.intersection(.deviceIndependentFlagsMask)
        return characters?.lowercased() == binding.key.lowercased() && mods == binding.modifiers
    }
}
