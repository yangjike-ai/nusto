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

import Combine
import Foundation
import Network

/// Wraps `NWPathMonitor` so the Remote controller can react to network
/// availability. Consumers `$isOnline` to skip backoff on recovery (jump
/// straight to a reconnect) and pause retries when the network drops.
///
/// Defaults `isOnline` to `true` so the controller doesn't sit waiting on
/// the first path callback (which arrives ~immediately, but has a tiny
/// window where we'd otherwise be stuck).
@MainActor
final class NetworkPathObserver: ObservableObject {
    @Published private(set) var isOnline: Bool = true

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "nusto.network-path")

    init(startsMonitoring: Bool = true) {
        guard startsMonitoring else { return }
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            // Hop to MainActor via Task (explicit) instead of DispatchQueue.main.async
            // — Swift 6 strict-concurrency flags the latter because the inner
            // closure has no actor isolation and captures self transitively.
            Task { @MainActor [weak self] in
                guard let self, self.isOnline != online else { return }
                self.isOnline = online
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}
