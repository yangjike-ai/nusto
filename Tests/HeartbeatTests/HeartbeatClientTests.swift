import Foundation
import XCTest
@testable import Nusto

final class HeartbeatClientTests: XCTestCase {
    override func tearDown() {
        HeartbeatClientURLProtocol.storage.reset()
        super.tearDown()
    }

    func testAnonymousHeartbeatPostsSnakeCaseBodyWithoutAuthorization() async throws {
        HeartbeatClientURLProtocol.storage.setHandler { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.absoluteString, "https://api.example.test/api/v1/mac/heartbeat")
            XCTAssertNil(request.value(forHTTPHeaderField: "authorization"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "content-type"), "application/json")

            let object = try requestJSON(from: request)
            XCTAssertEqual(object["protocol_version"] as? Int, 1)
            XCTAssertEqual(object["installation_id"] as? String, "inst_123")
            XCTAssertEqual(object["app_version"] as? String, "0.1.0")
            XCTAssertEqual(object["platform"] as? String, "macos")
            XCTAssertEqual(object["arch"] as? String, "arm64")
            XCTAssertEqual(object["channel"] as? String, "stable")
            XCTAssertNil(object["mac_device_id"])
            XCTAssertNotNil(object["metadata"] as? [String: Any])

            return try okResponse(for: request, body: """
            {"ok":true,"data":{"server_time":"2026-05-05T10:00:00.000Z","heartbeat_interval_seconds":3600,"update":{"update_available":false}}}
            """)
        }

        let response = try await makeClient().sendHeartbeat(
            baseURL: try XCTUnwrap(URL(string: "https://api.example.test")),
            token: nil,
            request: .fixture(macDeviceId: nil)
        )

        XCTAssertEqual(response.heartbeatIntervalSeconds, 3600)
        XCTAssertEqual(response.update, .noneAvailable)
    }

    func testRegisteredHeartbeatSendsBearerAndMacDeviceId() async throws {
        HeartbeatClientURLProtocol.storage.setHandler { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "authorization"), "Bearer token_123")
            let object = try requestJSON(from: request)
            XCTAssertEqual(object["mac_device_id"] as? String, "mac_123")
            return try okResponse(for: request, body: """
            {"ok":true,"data":{"server_time":"2026-05-05T10:00:00.000Z","heartbeat_interval_seconds":120,"update":{"update_available":false}}}
            """)
        }

        let response = try await makeClient().sendHeartbeat(
            baseURL: try XCTUnwrap(URL(string: "https://api.example.test")),
            token: "token_123",
            request: .fixture(macDeviceId: "mac_123")
        )

        XCTAssertEqual(response.heartbeatIntervalSeconds, 120)
    }

    func testHeartbeatRejectsPlainHTTPNonLoopbackBaseURLBeforeSending() async throws {
        HeartbeatClientURLProtocol.storage.setHandler { _ in
            XCTFail("Plain HTTP non-loopback heartbeat should not be sent")
            throw HeartbeatClientTestError.unreadableBody
        }

        do {
            _ = try await makeClient().sendHeartbeat(
                baseURL: try XCTUnwrap(URL(string: "http://api.example.test")),
                token: "token_123",
                request: .fixture(macDeviceId: "mac_123")
            )
            XCTFail("Expected invalid base URL")
        } catch let error as RemoteClientError {
            XCTAssertEqual(error, .invalidBaseURL)
        }
    }

    func testHeartbeatRejectsHTTPSBaseURLWithoutHostBeforeSending() async throws {
        HeartbeatClientURLProtocol.storage.setHandler { _ in
            XCTFail("Malformed HTTPS heartbeat should not be sent")
            throw HeartbeatClientTestError.unreadableBody
        }

        do {
            _ = try await makeClient().sendHeartbeat(
                baseURL: try XCTUnwrap(URL(string: "https:/api/v1")),
                token: "token_123",
                request: .fixture(macDeviceId: "mac_123")
            )
            XCTFail("Expected invalid base URL")
        } catch let error as RemoteClientError {
            XCTAssertEqual(error, .invalidBaseURL)
        }
    }

    func testHeartbeatAllowsPlainHTTPLocalhostForDevelopment() async throws {
        HeartbeatClientURLProtocol.storage.setHandler { request in
            XCTAssertEqual(request.url?.absoluteString, "http://localhost:3000/api/v1/mac/heartbeat")
            return try okResponse(for: request, body: """
            {"ok":true,"data":{"server_time":"2026-05-05T10:00:00.000Z","heartbeat_interval_seconds":3600,"update":{"update_available":false}}}
            """)
        }

        let response = try await makeClient().sendHeartbeat(
            baseURL: try XCTUnwrap(URL(string: "http://localhost:3000")),
            token: nil,
            request: .fixture(macDeviceId: nil)
        )

        XCTAssertEqual(response.heartbeatIntervalSeconds, 3600)
    }

    func testDecodesUpdateAvailableResponse() async throws {
        HeartbeatClientURLProtocol.storage.setHandler { request in
            try okResponse(for: request, body: """
            {"ok":true,"data":{"server_time":"2026-05-05T10:00:00.000Z","heartbeat_interval_seconds":3600,"update":{"update_available":true,"version":"0.2.0","download_url":"https://downloads.example.test/nusto-0.2.0.zip","sha256":"abc123","mandatory":true,"min_supported_version":"0.1.0","notes":"Release notes","published_at":"2026-05-05T09:00:00.000Z"}}}
            """)
        }

        let response = try await makeClient().sendHeartbeat(
            baseURL: try XCTUnwrap(URL(string: "https://api.example.test")),
            token: nil,
            request: .fixture(macDeviceId: nil)
        )

        guard case .available(let update) = response.update else {
            XCTFail("Expected available update")
            return
        }
        XCTAssertEqual(update.version, "0.2.0")
        XCTAssertEqual(update.downloadUrl, "https://downloads.example.test/nusto-0.2.0.zip")
        XCTAssertEqual(update.sha256, "abc123")
        XCTAssertTrue(update.mandatory)
    }

    func testMalformedAvailableUpdateDecodesAsNoneAvailable() async throws {
        HeartbeatClientURLProtocol.storage.setHandler { request in
            try okResponse(for: request, body: """
            {"ok":true,"data":{"server_time":"2026-05-05T10:00:00.000Z","heartbeat_interval_seconds":3600,"update":{"update_available":true,"version":42,"download_url":"https://downloads.example.test/nusto-0.2.0.zip","sha256":"abc123","mandatory":"yes"}}}
            """)
        }

        let response = try await makeClient().sendHeartbeat(
            baseURL: try XCTUnwrap(URL(string: "https://api.example.test")),
            token: nil,
            request: .fixture(macDeviceId: nil)
        )

        XCTAssertEqual(response.update, .noneAvailable)
    }

    func testRemoteErrorEnvelopeThrowsRemoteError() async throws {
        HeartbeatClientURLProtocol.storage.setHandler { request in
            (
                try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 401, httpVersion: nil, headerFields: nil)),
                Data("""
                {"ok":false,"error":{"code":"MAC_UNAUTHORIZED","message":"Bad token","request_id":"req_1"}}
                """.utf8)
            )
        }

        do {
            _ = try await makeClient().sendHeartbeat(
                baseURL: try XCTUnwrap(URL(string: "https://api.example.test")),
                token: "bad",
                request: .fixture(macDeviceId: "mac_123")
            )
            XCTFail("Expected remote error")
        } catch let error as RemoteClientError {
            XCTAssertEqual(error, .remoteError("MAC_UNAUTHORIZED", "Bad token"))
        }
    }

    private func makeClient() -> HeartbeatClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HeartbeatClientURLProtocol.self]
        return HeartbeatClient(session: URLSession(configuration: configuration))
    }
}

private extension HeartbeatRequest {
    static func fixture(macDeviceId: String?) -> HeartbeatRequest {
        HeartbeatRequest(
            protocolVersion: 1,
            installationId: "inst_123",
            macDeviceId: macDeviceId,
            appVersion: "0.1.0",
            buildNumber: "42",
            platform: "macos",
            arch: "arm64",
            channel: "stable",
            osVersion: "14.5",
            locale: "zh-Hans-CN",
            timezone: "Asia/Shanghai",
            features: HeartbeatFeatures(remotePairing: true, releaseCheck: true),
            metadata: [:]
        )
    }
}

private final class HeartbeatClientURLProtocol: URLProtocol, @unchecked Sendable {
    static let storage = HeartbeatClientURLProtocolStorage()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let (response, data) = try Self.storage.response(for: request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class HeartbeatClientURLProtocolStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    func setHandler(_ handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.withLock { self.handler = handler }
    }

    func response(for request: URLRequest) throws -> (HTTPURLResponse, Data) {
        try XCTUnwrap(lock.withLock { handler })(request)
    }

    func reset() {
        lock.withLock { handler = nil }
    }
}

private func okResponse(for request: URLRequest, body: String) throws -> (HTTPURLResponse, Data) {
    (
        try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)),
        Data(body.utf8)
    )
}

private func requestJSON(from request: URLRequest) throws -> [String: Any] {
    let data = try requestBodyData(from: request)
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func requestBodyData(from request: URLRequest) throws -> Data {
    if let body = request.httpBody {
        return body
    }
    let stream = try XCTUnwrap(request.httpBodyStream)
    stream.open()
    defer { stream.close() }

    var data = Data()
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 1024)
    defer { buffer.deallocate() }

    while stream.hasBytesAvailable {
        let count = stream.read(buffer, maxLength: 1024)
        if count < 0 {
            throw stream.streamError ?? HeartbeatClientTestError.unreadableBody
        }
        if count == 0 {
            break
        }
        data.append(buffer, count: count)
    }
    return data
}

private enum HeartbeatClientTestError: Error {
    case unreadableBody
}
