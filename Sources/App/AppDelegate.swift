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

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appModel = AppModel()
    private(set) lazy var bgController = BackgroundController(settings: appModel.settings)
    private(set) lazy var shortcutHandler = ShortcutHandler(appModel: appModel)
    private var windowControllers: [MainWindowController] = []
    private var keyMonitor: Any?

    private static let installCheckedKey = "nusto.quota.installChecked"

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        installKeyMonitor()
        spawnWindow()
        Task { @MainActor in await maybePromptInstall() }
    }

    func spawnWindow() {
        let controller = MainWindowController(appModel: appModel, bgController: bgController)
        controller.showWindow(nil)
        windowControllers.append(controller)
    }

    @MainActor
    private func maybePromptInstall() async {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        guard !UserDefaults.standard.bool(forKey: Self.installCheckedKey) else { return }

        let installer = ClaudeStatusLineInstaller()
        let claudeExists = FileManager.default.fileExists(atPath: installer.claudeDir.path)
        guard claudeExists else {
            UserDefaults.standard.set(true, forKey: Self.installCheckedKey)
            return
        }

        if FileManager.default.fileExists(atPath: installer.scriptURL.path) {
            UserDefaults.standard.set(true, forKey: Self.installCheckedKey)
            return
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        panel.title = "nusto"
        panel.center()

        let host = NSHostingView(rootView: QuotaInstallModal(
            onInstall: { [weak panel] in
                try? installer.install()
                UserDefaults.standard.set(true, forKey: Self.installCheckedKey)
                panel?.close()
            },
            onSkip: { [weak panel] in
                UserDefaults.standard.set(true, forKey: Self.installCheckedKey)
                panel?.close()
            }
        ))
        // Same fix as MainWindowController: don't push SwiftUI intrinsic size
        // back into AppKit's constraint solver mid display cycle.
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: 480, height: 320)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.makeKeyAndOrderFront(nil)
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
