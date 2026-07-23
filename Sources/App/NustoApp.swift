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

import SwiftUI
import GhosttyKit
import Darwin

enum NustoMainRouter {
    static func run(
        arguments: [String],
        readToken: () -> String?,
        retire: (UpdateLockRetirementRequest) -> Int32,
        startApp: () -> Void
    ) -> Int32? {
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

struct NustoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        if appDelegate.launchPolicy.allowsGhosttyStartup {
            let info = ghostty_info()
            print("[nusto] ghostty version: \(String(cString: info.version))")
        }
    }

    var body: some Scene {
        Settings {
            if appDelegate.launchPolicy.allowsNormalUI,
               let appModel = appDelegate.appModel,
               let bgController = appDelegate.bgController {
                SettingsRoot()
                    .environmentObject(appModel)
                    .environmentObject(bgController)
            } else {
                EmptyView()
            }
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 960, height: 680)
    }
}

@main
enum NustoMain {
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
            startApp: {
                NustoApp.main()
            }
        )
        if let status {
            Darwin.exit(status)
        }
    }
}
