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
import GhosttyKit
import Darwin

enum NustoMainRouter {
    static func run(
        arguments: [String],
        readToken: () -> String?,
        retire: (UpdateLockRetirementRequest) -> Int32,
        swapApps: (UpdateInstallAppSwapRequest) -> Int32,
        completeInstall: (UpdateInstallCompletionRequest) -> Int32,
        deferredRelaunch: (
            UpdateDeferredRelaunchRequest
        ) -> Int32 = {
            UpdateDeferredRelaunchCommand(request: $0).run()
        },
        startApp: () -> Void
    ) -> Int32? {
        if arguments.dropFirst().first
            == UpdateDeferredRelaunchRequest.argument {
            guard let request = UpdateDeferredRelaunchRequest.parse(
                arguments: arguments
            ) else {
                return 64
            }
            return deferredRelaunch(request)
        }
        if arguments.dropFirst().first == UpdateInstallCompletionRequest.argument {
            guard let tokenString = readToken(),
                  let token = UUID(uuidString: tokenString),
                  token.uuidString == tokenString,
                  let request = UpdateInstallCompletionRequest.parse(
                    arguments: arguments,
                    token: token
                  ) else {
                return 64
            }
            return completeInstall(request)
        }
        if arguments.dropFirst().first == UpdateInstallAppSwapRequest.argument
            || arguments.dropFirst().first == UpdateInstallAppSwapRequest.recoveryArgument {
            guard let tokenString = readToken(),
                  let token = UUID(uuidString: tokenString),
                  token.uuidString == tokenString,
                  let request = UpdateInstallAppSwapRequest.parse(
                    arguments: arguments,
                    token: token
                  ) else {
                return 64
            }
            return swapApps(request)
        }
        guard arguments.dropFirst().first == "--internal-retire-update-lock" else {
            startApp()
            return nil
        }
        guard arguments.count == 5,
              arguments[2].hasPrefix("/"),
              let transactionID = UUID(uuidString: arguments[3]),
              transactionID.uuidString == arguments[3],
              let helperPID = Int32(arguments[4]),
              helperPID > 0,
              let tokenString = readToken(),
              let token = UUID(uuidString: tokenString),
              token.uuidString == tokenString else {
            return 64
        }
        return retire(UpdateLockRetirementRequest(
            root: URL(fileURLWithPath: arguments[2], isDirectory: true).standardizedFileURL,
            transactionID: transactionID,
            token: token,
            helperPID: helperPID
        ))
    }
}

#if D5_EVIDENCE_HARNESS
enum D5EvidenceMainRouter {
    static func run(arguments: [String]) -> Int32? {
        D5UpdateBrokerMainCommand.run(arguments: arguments)
    }
}
#endif

@main
enum NustoMain {
    /// NSApplication.delegate is weak, so the AppDelegate must be retained
    /// for the lifetime of the process (the role
    /// `@NSApplicationDelegateAdaptor` used to play). Written once on the
    /// main actor at startup and only read by ARC afterwards.
    nonisolated(unsafe) private static var retainedDelegate: AppDelegate?

    @MainActor
    static func main() {
        #if D5_EVIDENCE_HARNESS
        if let status = D5EvidenceMainRouter.run(
            arguments: ProcessInfo.processInfo.arguments
        ) {
            Darwin.exit(status)
        }
        #endif
        let status = NustoMainRouter.run(
            arguments: ProcessInfo.processInfo.arguments,
            readToken: { readLine(strippingNewline: true) },
            retire: { request in
                UpdateLockRetirementCommand(request: request).run()
            },
            swapApps: { request in
                UpdateInstallAppSwapCommand(request: request).run()
            },
            completeInstall: { request in
                UpdateInstallCompletionCommand(request: request).run()
            },
            startApp: {
                let interruptedRecovery = UpdateInterruptedInstallRecovery
                    .runBeforeAppStartup()
                if interruptedRecovery != .continueStartup {
                    UpdateDiagnosticsLog.event(
                        "startup interrupted install recovery: \(interruptedRecovery)"
                    )
                }
                guard interruptedRecovery != .exitAfterRelaunch else {
                    return
                }
                runAppKitApp()
            }
        )
        if let status {
            Darwin.exit(status)
        }
    }

    /// nusto is pure AppKit: every window (main, settings) is an NSWindow
    /// hosting NSHostingViews, and the menu bar is built by
    /// MainMenuBuilder. Historically the app was a SwiftUI `App` whose only
    /// scene was a `Settings { EmptyView() }` stub kept to satisfy the App
    /// protocol — on macOS 26 that scene was a recurring fault source:
    ///
    /// - The system itself opens/restores the scene (the app menu's 设置…
    ///   item is SwiftUI's default Settings command, and state restoration
    ///   reopens the scene window at launch) while programmatic opens are
    ///   blocked — producing a blank "Nusto 设置" window.
    /// - SwiftUI replaced the AppKit-built NSApp.mainMenu with its default
    ///   menu, dropping the custom File / Edit menus, and `.commands`
    ///   overrides were ignored, so the 设置… item could not be rerouted.
    /// - Scene content never rendered in this app at all (the scene window
    ///   stayed empty even with real content), and SwiftUI's
    ///   AppKitApplication breaks Edit-menu key equivalents (see
    ///   GhosttyTerminalView.performKeyEquivalent).
    ///
    /// With no SwiftUI App layer there is no scene to open or restore, the
    /// custom menu stays in charge, and every open-Settings entry point
    /// funnels through SettingsWindowController.
    @MainActor
    private static func runAppKitApp() {
        let app = NSApplication.shared
        // The whole UI is dark-only by design (Palette colors are hardcoded
        // dark), but nothing pinned the appearance — so adaptive materials
        // (NSVisualEffectView hudWindow, Liquid Glass, toggles) rendered
        // light when macOS was in light mode. Pin dark app-wide.
        app.appearance = NSAppearance(named: .darkAqua)
        let delegate = AppDelegate()
        app.delegate = delegate
        retainedDelegate = delegate
        if delegate.launchPolicy.allowsGhosttyStartup {
            let info = ghostty_info()
            print("[nusto] ghostty version: \(String(cString: info.version))")
        }
        app.run()
    }
}
