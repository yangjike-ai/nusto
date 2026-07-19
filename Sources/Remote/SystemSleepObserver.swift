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

@preconcurrency import AppKit
import Combine

/// Subscribes to `NSWorkspace.willSleepNotification` /
/// `didWakeNotification` and republishes the boolean so RemoteController
/// can stop retrying during sleep (zero requests during the sleep window)
/// and reconnect immediately on wake.
///
/// Wake includes a 1s buffer so `NWPathMonitor` has settled before the
/// controller tries a fresh connection — otherwise on wake we'd often
/// race against "still offline".
@MainActor
final class SystemSleepObserver: ObservableObject {
    @Published private(set) var isAsleep: Bool = false

    // nonisolated(unsafe): these tokens are written exactly once (init,
    // synchronously on MainActor) and read exactly once (deinit, possibly
    // off-actor). The Swift 6 isolation check is overly conservative here
    // — there's no race because nothing else touches them.
    nonisolated(unsafe) private var willSleepObserver: NSObjectProtocol?
    nonisolated(unsafe) private var didWakeObserver: NSObjectProtocol?

    init(observesWorkspaceSleep: Bool = true) {
        guard observesWorkspaceSleep else { return }
        let nc = NSWorkspace.shared.notificationCenter
        willSleepObserver = nc.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isAsleep = true
            }
        }
        didWakeObserver = nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.isAsleep = false
            }
        }
    }

    deinit {
        if let willSleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(willSleepObserver)
        }
        if let didWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(didWakeObserver)
        }
    }
}
