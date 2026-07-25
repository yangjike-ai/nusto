// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later. See LICENSE.

import Foundation

/// View-facing state for the About pane's UPDATE card.
///
/// Single source of truth derived from the three live signals
/// (`UpdateState`, `HeartbeatController.isChecking`,
/// `HeartbeatController.lastCheckedAt`, `HeartbeatController.latestError`).
/// Precedence rules are concentrated in `from(...)` so the view body is a
/// straight switch.
enum UpdateDisplayState: Equatable {
    case neverChecked
    case checking
    case upToDate
    case blocked
    case downloading(version: String)
    case verifying(version: String)
    case readyToInstall(UpdateReady)
    case installing(version: String)
    case failed(message: String)

    static func from(
        updateState: UpdateState,
        isChecking: Bool,
        lastCheckedAt: Date?,
        heartbeatError: String?,
        serverReportedUpdateAvailable: Bool? = nil
    ) -> UpdateDisplayState {
        // 1. Active update process trumps everything.
        switch updateState {
        case .downloading(let v):     return .downloading(version: v)
        case .verifying(let v):       return .verifying(version: v)
        case .readyToInstall(let r):  return .readyToInstall(r)
        case .installing(let v):      return .installing(version: v)
        case .failed(let reason):
            return .failed(message: reason.errorDescription ?? "")
        case .idle:
            break   // fall through
        }

        // 2. Currently checking.
        if isChecking {
            return .checking
        }

        // 3. Heartbeat error (only meaningful when state is idle).
        if let err = heartbeatError, !err.isEmpty {
            return .failed(message: err)
        }

        // 4. An idle state is only "up to date" after the server explicitly
        // reported that no update is available. If an update was offered but
        // the local pipeline stayed idle, surface the blocked state instead.
        switch serverReportedUpdateAvailable {
        case true:
            return .blocked
        case false:
            return .upToDate
        case nil:
            return .neverChecked
        }
    }
}
