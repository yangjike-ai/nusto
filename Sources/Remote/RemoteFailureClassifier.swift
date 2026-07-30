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

import Foundation

/// What kind of failure happened, and what the controller should do about
/// it. `transient` retries with backoff; `rateLimited` honors a server-given
/// delay; `revoked / deviceRemoved / versionMismatch` stop forever (no
/// zombie retry storms).
enum RemoteFailureKind: Equatable {
    case networkDown
    case transient
    case rateLimited(after: TimeInterval)
    case revoked
    case deviceRemoved
    case versionMismatch
    case unknown
}

/// Pure-function classifier — no side effects, easy to unit test. Decides
/// the kind of failure based on whatever signal the controller has at the
/// failure site (HTTP status, WS close code, app-level error event).
enum RemoteFailureClassifier {
    /// HTTP status from the registration / pairing REST endpoints.
    /// `retryAfter` is the raw `Retry-After` header value (seconds).
    static func classify(httpStatus: Int, retryAfter: String?) -> RemoteFailureKind {
        switch httpStatus {
        case 401, 403:
            return .revoked
        case 404, 410:
            return .deviceRemoved
        case 429:
            if let raw = retryAfter, let secs = TimeInterval(raw) {
                return .rateLimited(after: secs)
            }
            return .rateLimited(after: 60)
        case 500...599:
            return .transient
        default:
            return .unknown
        }
    }

    /// WebSocket close code from `URLSessionWebSocketTask.closeCode`. Custom
    /// 4xxx codes are nusto-specific (see spec §E.8).
    static func classify(wsCloseCode: Int, reason: String?) -> RemoteFailureKind {
        switch wsCloseCode {
        case 1000, 1001:
            return .transient
        case 1008:
            return .revoked
        case 4001:
            return .revoked
        case 4002:
            return .deviceRemoved
        case 4003:
            return .versionMismatch
        case 4101:
            if let raw = reason, let secs = TimeInterval(raw) {
                return .rateLimited(after: secs)
            }
            return .rateLimited(after: 60)
        case 4102:
            return .rateLimited(after: 300)
        default:
            return .transient
        }
    }

    /// In-band app-level error event — server sends `{type: "error", code: ...}`
    /// over an otherwise-healthy socket. `retryAfter` is in seconds, parsed
    /// from the payload's `retryAfter` field (when present).
    static func classify(appErrorCode: String, retryAfter: TimeInterval?) -> RemoteFailureKind {
        switch appErrorCode {
        case "unauthorized":
            return .revoked
        case "forbidden":
            return .revoked
        case "device_removed":
            return .deviceRemoved
        case "version_too_old":
            return .versionMismatch
        case "rate_limit":
            return .rateLimited(after: retryAfter ?? 60)
        default:
            return .unknown
        }
    }
}
