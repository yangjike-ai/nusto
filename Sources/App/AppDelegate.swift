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
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var appModel: AppModel?
    private let startupLanguageOverride: String
    private let updateBootstrapDisposition: UpdateBootstrapRootRecoveryDisposition
    let launchPolicy: AppLaunchLifecyclePolicy
    private(set) lazy var bgController = appModel.map { BackgroundController(settings: $0.settings) }
    private(set) lazy var shortcutHandler = appModel.map { ShortcutHandler(appModel: $0) }
    private(set) lazy var finderService = appModel.map { FinderService(appModel: $0) }
    /// Selector targets for the main menu. Must be retained for the lifetime
    /// of the app — NSMenuItem holds only a weak reference to its target.
    let menuActions = NustoMenuActions()
    private var windowControllers: [MainWindowController] = []
    private var keyMonitor: Any?
    private var newWindowObserver: NSObjectProtocol?
    private var grokDetectionCancellable: AnyCancellable?
    private var grokPermissionPanel: NSPanel?
    private var grokWasDetected = false
    private var grokPromptEligible = false
    #if PERFORMANCE_HARNESS
    private var localPipelineHarnessTask: Task<Void, Never>?
    #endif
    #if D5_EVIDENCE_HARNESS
    private let d5EvidenceConfiguration: D5EvidenceConfiguration?
    private let d5EvidenceOperation: (D5EvidenceConfiguration) async -> Int32
    private let terminateHeadlessProcess: (Int32) -> Void
    #endif

    private static let installCheckedKey = "nusto.quota.installChecked"
    private static let hookCheckedKey = "nusto.quota.hookChecked"
    private static let kimiHookCheckedKey = "nusto.quota.kimiHookChecked"
    private static let grokPermissionsCheckedKey = "nusto.grok.permissionsChecked"

    override init() {
        let environment = ProcessInfo.processInfo.environment
        #if D5_EVIDENCE_HARNESS
        let allowedRoot = (Bundle.main.object(forInfoDictionaryKey: "NustoD5EvidenceAllowedRoot") as? String)
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        let resolution = AppLaunchResolution<AppBootstrap>.resolve(
            environment: environment,
            bundleIdentifier: Bundle.main.bundleIdentifier,
            allowedRoot: allowedRoot,
            makeNormalBootstrap: { AppBootstrap.make(environment: environment) },
            makeEvidenceBootstrap: { configuration in
                try? AppBootstrap.makeForD5Evidence(configuration: configuration)
            }
        )
        self.appModel = resolution.bootstrap?.appModel
        self.startupLanguageOverride = resolution.bootstrap?.startupLanguageOverride ?? "system"
        self.updateBootstrapDisposition =
            resolution.bootstrap?.updateBootstrapDisposition ?? .blocked
        self.launchPolicy = resolution.bootstrap?.launchPolicy
            ?? AppLaunchLifecyclePolicy(selection: resolution.selection)
        self.d5EvidenceConfiguration = resolution.evidenceConfiguration
        self.d5EvidenceOperation = { configuration in
            await D5EvidenceHarness.execute(configuration: configuration)
        }
        self.terminateHeadlessProcess = { Darwin.exit($0) }
        #else
        let resolution = AppLaunchResolution<AppBootstrap>.resolve(
            environment: environment,
            makeNormalBootstrap: { AppBootstrap.make(environment: environment) }
        )
        self.appModel = resolution.bootstrap?.appModel
        self.startupLanguageOverride = resolution.bootstrap?.startupLanguageOverride ?? "system"
        self.updateBootstrapDisposition =
            resolution.bootstrap?.updateBootstrapDisposition ?? .blocked
        self.launchPolicy = resolution.bootstrap?.launchPolicy
            ?? AppLaunchLifecyclePolicy(selection: resolution.selection)
        #endif
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard launchPolicy.allowsNormalUI else { return }
        // Apply the user's language override (if any) before any view loads
        // so Bundle's localized-string lookup picks up the chosen catalog.
        // The bootstrap reads the same selected settings store used by AppModel.
        applyLanguageOverrideIfNeeded()

        // Register early so service messages dispatched while the app is
        // still launching don't get dropped. FinderService's pendingAction
        // path covers the case where a request arrives before AppModel has
        // finished hydrating workspaces from disk.
        NSApp.servicesProvider = finderService
        NSUpdateDynamicServices()
    }

    /// Reads `settings.general.languageOverride` and, if it's anything other
    /// than `"system"`, sets `AppleLanguages` so `Bundle` resolves to the
    /// chosen catalog. Changes only take full effect on next launch — this
    /// hook runs before any window loads, which is the earliest point we
    /// can guarantee no localized string has been resolved yet.
    private func applyLanguageOverrideIfNeeded() {
        let override = startupLanguageOverride
        guard launchPolicy.allowsAutomaticUserDefaultsWrites, override != "system" else { return }
        UserDefaults.standard.set([override], forKey: "AppleLanguages")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard launchPolicy.allowsNormalUI else {
            NSApp.setActivationPolicy(.prohibited)
            #if D5_EVIDENCE_HARNESS
            Task { [launchPolicy, d5EvidenceConfiguration, d5EvidenceOperation, terminateHeadlessProcess] in
                await D5EvidenceLifecycle.run(
                    selection: launchPolicy.selection,
                    configuration: d5EvidenceConfiguration,
                    operation: d5EvidenceOperation,
                    terminate: terminateHeadlessProcess
                )
            }
            #endif
            return
        }
        NSApp.setActivationPolicy(.regular)
        installMainMenu()
        installKeyMonitor()
        if let appModel, let bgController {
            SettingsWindowController.shared.configure(
                appModel: appModel, bgController: bgController
            )
        }
        spawnWindow()
        observeGrokDetection()
        grokWasDetected = GrokCLIDetector.isDetected(
            home: appModel?.grokHomeSelection
        )
        _ = UpdateInstallHealthConfirmation.confirmIfRequested()
        #if PERFORMANCE_HARNESS
        if let harness = LocalPipelinePerformanceHarness.resolve(
            environment: ProcessInfo.processInfo.environment
        ) {
            localPipelineHarnessTask = Task { @MainActor in
                await harness.run()
                NSApp.terminate(nil)
            }
        }
        #endif
        Task { @MainActor in
            guard launchPolicy.allowsLaunchMaintenance else { return }
            while await UpdateInstallHealthConfirmation
                .waitForInstallerToFinishIfRequested() == .timedOutStillLive {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
            let bundle = Bundle.main
            let updateStartupOutcome = await UpdateStartupMaintenanceScheduler.runIfAllowed(
                allowsLaunchMaintenance: launchPolicy.allowsLaunchMaintenance,
                environment: ProcessInfo.processInfo.environment,
                bootstrapDisposition: updateBootstrapDisposition,
                currentVersion: bundle.infoDictionary?[
                    "CFBundleShortVersionString"
                ] as? String ?? "dev",
                bundleIdentifier: bundle.bundleIdentifier
            )
            appModel?.completeUpdateStartupMaintenance(updateStartupOutcome)
            await maybePromptInstall()
            // Silently refresh the on-disk status-line script if its body
            // has drifted from the compiled version (user upgraded nusto
            // since their last install). No prompt — they already opted in.
            try? ClaudeStatusLineInstaller().refreshScriptIfStale()
            try? ClaudeHookInstaller().refreshScriptIfInstalled()
            await maybePromptHookInstall()
            await maybePromptKimiHookInstall()
            grokPromptEligible = true
            maybePromptGrokPermissionsIfDetected()
        }
    }

    /// Build the top-of-screen menu, wire `NustoMenuActions` selectors to
    /// our retained instance, and observe `.nustoNewWindow` so File →
    /// New Window spawns another MainWindowController. Standard AppKit
    /// selectors (NSText.copy(_:), NSWindow.performClose(_:), etc.) keep
    /// `target = nil` and resolve through the responder chain.
    private func installMainMenu() {
        let main = MainMenuBuilder.build()
        NSApp.mainMenu = main
        wireMenuActionTargets(in: main)

        newWindowObserver = NotificationCenter.default.addObserver(
            forName: .nustoNewWindow, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.spawnWindow()
            }
        }
    }

    /// Walk every submenu and assign `target = menuActions` to items whose
    /// action selector is implemented on `NustoMenuActions`. AppKit's menu
    /// validation looks the target up first, then walks the responder
    /// chain when target is nil — so this is what makes our custom items
    /// dispatch instead of disabling.
    private func wireMenuActionTargets(in menu: NSMenu) {
        for item in menu.items {
            if let sel = item.action,
               NustoMenuActions.instancesRespond(to: sel) {
                item.target = menuActions
            }
            if let submenu = item.submenu {
                wireMenuActionTargets(in: submenu)
            }
        }
    }

    func spawnWindow() {
        guard let appModel, let bgController else { return }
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
            // Don't flip the checked pref — user might install claude later, and
            // we want the next launch (post-install) to re-prompt. The check is
            // cheap (single fileExists) so re-running every launch is fine.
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
        panel.title = "Nusto"
        // Transparent chrome so the content's .glassSurface material shows
        // through instead of an opaque window background.
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.center()

        let host = NSHostingView(rootView: QuotaInstallModal(
            onInstall: { [weak panel] in
                do {
                    try installer.install()
                    UserDefaults.standard.set(true, forKey: Self.installCheckedKey)
                } catch {
                    // Install threw (e.g., ~/.claude/settings.json locked, permission
                    // denied). Don't flip the checked pref so the next launch
                    // re-prompts and the user gets another chance to retry.
                }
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

    @MainActor
    private func maybePromptHookInstall() async {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        guard !UserDefaults.standard.bool(forKey: Self.hookCheckedKey) else { return }

        let installer = ClaudeHookInstaller()
        let claudeExists = FileManager.default.fileExists(atPath: installer.claudeDir.path)
        guard claudeExists else {
            // Same defer-until-claude-exists rationale as maybePromptInstall.
            return
        }
        // If already installed (manually or via Settings toggle), nothing to ask.
        if installer.isInstalled || ClaudeHookInstaller.isEnabledByUser {
            UserDefaults.standard.set(true, forKey: Self.hookCheckedKey)
            return
        }

        let alert = NSAlert()
        alert.messageText = String(localized: "appDelegate.installHook.title")
        alert.informativeText = String(localized: "appDelegate.installHook.body")
        alert.alertStyle = .informational
        alert.addButton(withTitle: String(localized: "appDelegate.installHook.install"))
        alert.addButton(withTitle: String(localized: "appDelegate.installHook.notNow"))

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            do {
                try installer.install()
                ClaudeHookInstaller.setEnabledPref(true)
                UserDefaults.standard.set(true, forKey: Self.hookCheckedKey)
            } catch {
                // Install threw — don't flip the checked pref so the user gets
                // another chance on the next launch instead of having to dig
                // into Settings → Quota.
            }
        } else {
            // User clicked "Not now" — express intent recorded.
            UserDefaults.standard.set(true, forKey: Self.hookCheckedKey)
        }
    }

    @MainActor
    private func maybePromptKimiHookInstall() async {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        guard !UserDefaults.standard.bool(forKey: Self.kimiHookCheckedKey) else { return }

        let installer = KimiHookInstaller()
        let kimiExists = FileManager.default.fileExists(atPath: installer.kimiDir.path)
        guard kimiExists else {
            // Same defer-until-kimi-exists rationale as maybePromptInstall.
            return
        }
        // If already installed (manually or via Settings toggle), nothing to ask.
        if installer.isInstalled || KimiHookInstaller.isEnabledByUser {
            UserDefaults.standard.set(true, forKey: Self.kimiHookCheckedKey)
            return
        }

        let alert = NSAlert()
        alert.messageText = String(localized: "appDelegate.installKimiHook.title")
        alert.informativeText = String(localized: "appDelegate.installKimiHook.body")
        alert.alertStyle = .informational
        alert.addButton(withTitle: String(localized: "appDelegate.installHook.install"))
        alert.addButton(withTitle: String(localized: "appDelegate.installHook.notNow"))

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            do {
                try installer.install()
                KimiHookInstaller.setEnabledPref(true)
                UserDefaults.standard.set(true, forKey: Self.kimiHookCheckedKey)
            } catch {
                // Install threw — don't flip the checked pref so the user gets
                // another chance on the next launch.
            }
        } else {
            // User clicked "Not now" — express intent recorded.
            UserDefaults.standard.set(true, forKey: Self.kimiHookCheckedKey)
        }
    }

    private func observeGrokDetection() {
        grokDetectionCancellable = PaneAIRegistry.shared.$aiKindByPaneId
            .map { $0.values.contains(.grok) }
            .removeDuplicates()
            .sink { [weak self] detected in
                guard let self, detected else { return }
                self.grokWasDetected = true
                if self.grokPromptEligible {
                    self.maybePromptGrokPermissionsIfDetected()
                }
            }
    }

    @MainActor
    private func maybePromptGrokPermissionsIfDetected() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return
        }
        guard launchPolicy.allowsAutomaticUserDefaultsWrites,
              grokWasDetected,
              !UserDefaults.standard.bool(forKey: Self.grokPermissionsCheckedKey),
              grokPermissionPanel == nil,
              let appModel
        else { return }

        if appModel.settings.quota.trackGrokStatus
            || appModel.settings.quota.readGrokAccountUsage {
            UserDefaults.standard.set(true, forKey: Self.grokPermissionsCheckedKey)
            return
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 390),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        panel.title = "Grok Build"
        // Transparent chrome so the content's .glassSurface material shows
        // through instead of an opaque window background.
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.center()
        let host = NSHostingView(rootView: GrokPermissionPrompt(
            initialTrackStatus: appModel.settings.quota.trackGrokStatus,
            initialReadAccountUsage: appModel.settings.quota.readGrokAccountUsage,
            onConfirm: { [weak self, weak panel, weak appModel] track, usage in
                guard let self, let appModel else { return }
                var updated = appModel.settings
                updated.quota.trackGrokStatus = track
                updated.quota.readGrokAccountUsage = usage
                appModel.settings = updated
                appModel.saveState()
                UserDefaults.standard.set(
                    true,
                    forKey: Self.grokPermissionsCheckedKey
                )
                panel?.close()
                self.grokPermissionPanel = nil
            },
            onNotNow: { [weak self, weak panel] in
                UserDefaults.standard.set(
                    true,
                    forKey: Self.grokPermissionsCheckedKey
                )
                panel?.close()
                self?.grokPermissionPanel = nil
            }
        ))
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: 500, height: 390)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        grokPermissionPanel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    /// macOS 26 injects a system 设置… item into the app menu (next to the
    /// one MainMenuBuilder installs) whose action is `showSettingsWindow:`.
    /// Left unanswered, the system opens an empty settings shell titled
    /// "Nusto 设置" — the blank settings window. Answering the action here
    /// routes it to the real, AppKit-managed settings window.
    @objc func showSettingsWindow(_ sender: Any?) {
        SettingsWindowController.shared.show()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    // Secure event input is process-wide and must not leak onto other apps:
    // release it while we're inactive, re-apply (if a focused pane is at a
    // password prompt) when we come back. Mirrors Ghostty's SecureInput.
    func applicationDidBecomeActive(_ notification: Notification) {
        SecureInputCoordinator.shared.setAppActive(true)
    }

    func applicationDidResignActive(_ notification: Notification) {
        SecureInputCoordinator.shared.setAppActive(false)
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard launchPolicy.allowsNormalTerminationCleanup else { return }
        appModel?.saveState()
        appModel?.shutdownGrokIntegration()
        appModel?.stopBrowserMCP()
        SecureInputCoordinator.shared.releaseAll()
        if let token = newWindowObserver {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            for binding in ShortcutDefinitions.all where event.matches(binding) {
                self.shortcutHandler?.handle(binding.action)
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
