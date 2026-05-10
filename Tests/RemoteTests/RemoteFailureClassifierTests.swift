// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.

import XCTest
@testable import Nusto

final class RemoteFailureClassifierTests: XCTestCase {
    // MARK: - HTTP

    func test_http_401_isRevoked() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(httpStatus: 401, retryAfter: nil),
            .revoked
        )
    }

    func test_http_403_isRevoked() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(httpStatus: 403, retryAfter: nil),
            .revoked
        )
    }

    func test_http_404_isDeviceRemoved() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(httpStatus: 404, retryAfter: nil),
            .deviceRemoved
        )
    }

    func test_http_410_isDeviceRemoved() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(httpStatus: 410, retryAfter: nil),
            .deviceRemoved
        )
    }

    func test_http_429_withHeader_isRateLimitedWithSeconds() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(httpStatus: 429, retryAfter: "120"),
            .rateLimited(after: 120)
        )
    }

    func test_http_429_withoutHeader_defaults60() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(httpStatus: 429, retryAfter: nil),
            .rateLimited(after: 60)
        )
    }

    func test_http_503_isTransient() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(httpStatus: 503, retryAfter: nil),
            .transient
        )
    }

    // MARK: - WebSocket close codes

    func test_ws_1000_isTransient() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(wsCloseCode: 1000, reason: nil),
            .transient
        )
    }

    func test_ws_1008_isRevoked() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(wsCloseCode: 1008, reason: nil),
            .revoked
        )
    }

    func test_ws_4001_isRevoked() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(wsCloseCode: 4001, reason: nil),
            .revoked
        )
    }

    func test_ws_4002_isDeviceRemoved() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(wsCloseCode: 4002, reason: nil),
            .deviceRemoved
        )
    }

    func test_ws_4003_isVersionMismatch() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(wsCloseCode: 4003, reason: nil),
            .versionMismatch
        )
    }

    func test_ws_4101_withReason_usesReasonSeconds() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(wsCloseCode: 4101, reason: "30"),
            .rateLimited(after: 30)
        )
    }

    func test_ws_4102_uses5min() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(wsCloseCode: 4102, reason: nil),
            .rateLimited(after: 300)
        )
    }

    // MARK: - App-level error events

    func test_app_unauthorized_isRevoked() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(appErrorCode: "unauthorized", retryAfter: nil),
            .revoked
        )
    }

    func test_app_forbidden_isRevoked() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(appErrorCode: "forbidden", retryAfter: nil),
            .revoked
        )
    }

    func test_app_device_removed_isDeviceRemoved() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(appErrorCode: "device_removed", retryAfter: nil),
            .deviceRemoved
        )
    }

    func test_app_version_too_old_isVersionMismatch() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(appErrorCode: "version_too_old", retryAfter: nil),
            .versionMismatch
        )
    }

    func test_app_rate_limit_withRetryAfter_usesIt() {
        XCTAssertEqual(
            RemoteFailureClassifier.classify(appErrorCode: "rate_limit", retryAfter: 90),
            .rateLimited(after: 90)
        )
    }
}
