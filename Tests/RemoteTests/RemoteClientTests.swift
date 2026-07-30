import Foundation
import XCTest
@testable import Nusto

final class RemoteClientTests: XCTestCase {
    override func tearDown() {
        RemoteClientURLProtocol.storage.reset()
        super.tearDown()
    }

    func testCredentialStoreAppliesAndClearsRegistration() {
        var store = RemoteCredentialStore(settings: .defaults)

        XCTAssertFalse(store.isRegistered)
        XCTAssertNil(store.bearerToken)

        store.applyRegistration(RemoteRegisterResponse(
            macDeviceId: "mac_123",
            macAccessToken: "token_123",
            serverTime: "2026-05-04T00:00:00.000Z"
        ))

        XCTAssertTrue(store.isRegistered)
        XCTAssertEqual(store.bearerToken, "token_123")
        XCTAssertEqual(store.settings.macDeviceId, "mac_123")

        store.settings.enabled = true
        store.clearRegistration()

        XCTAssertFalse(store.isRegistered)
        XCTAssertFalse(store.settings.enabled)
        XCTAssertNil(store.settings.macDeviceId)
        XCTAssertNil(store.settings.macAccessToken)
    }

    func testRegisterPostsProtocolEnvelopeAndDecodesPayload() async throws {
        RemoteClientURLProtocol.storage.setHandler { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.absoluteString, "https://remote.example.test/api/v1/mac/register")
            XCTAssertNil(request.value(forHTTPHeaderField: "authorization"))

            let body = try requestBodyData(from: request)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertNil(object["invite_token"])
            XCTAssertEqual(object["device_label"] as? String, "Quying Mac")

            return (
                try XCTUnwrap(HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )),
                Data("""
                {"ok":true,"data":{"mac_device_id":"mac_1","mac_access_token":"token_1","server_time":"2026-05-04T00:00:00.000Z"}}
                """.utf8)
            )
        }

        let response = try await makeClient().register(
            baseURL: try XCTUnwrap(URL(string: "https://remote.example.test")),
            deviceLabel: "Quying Mac"
        )

        XCTAssertEqual(response.macDeviceId, "mac_1")
        XCTAssertEqual(response.macAccessToken, "token_1")
    }

    func testPairingChallengeSendsBearerTokenAndBody() async throws {
        RemoteClientURLProtocol.storage.setHandler { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.absoluteString, "https://remote.example.test/api/v1/mac/pairing-challenges")
            XCTAssertEqual(request.value(forHTTPHeaderField: "authorization"), "Bearer token_1")

            let body = try requestBodyData(from: request)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(object["ttl_seconds"] as? Int, 300)
            XCTAssertEqual(object["label_hint"] as? String, "nusto")

            return (
                try XCTUnwrap(HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )),
                Data("""
                {"ok":true,"data":{"challenge_id":"chal_1","pairing_url":"https://remote.example.test/pair?code=123456","expires_at":"2026-05-04T00:05:00.000Z"}}
                """.utf8)
            )
        }

        let response = try await makeClient().createPairingChallenge(
            baseURL: try XCTUnwrap(URL(string: "https://remote.example.test")),
            token: "token_1"
        )

        XCTAssertEqual(response.challengeId, "chal_1")
        XCTAssertEqual(response.pairingUrl, "https://remote.example.test/pair?code=123456")
    }

    func testErrorEnvelopeThrowsRemoteError() async throws {
        RemoteClientURLProtocol.storage.setHandler { request in
            (
                try XCTUnwrap(HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 401,
                    httpVersion: nil,
                    headerFields: nil
                )),
                Data("""
                {"ok":false,"error":{"code":"unauthorized","message":"Bad token","request_id":"req_1"}}
                """.utf8)
            )
        }

        do {
            _ = try await makeClient().createPairingChallenge(
                baseURL: try XCTUnwrap(URL(string: "https://remote.example.test")),
                token: "bad"
            )
            XCTFail("Expected remote error")
        } catch let error as RemoteClientError {
            XCTAssertEqual(error, .remoteError("unauthorized", "Bad token"))
        }
    }

    func testMacWebSocketURLAdvertisesVersionedAdditiveFeatures() throws {
        let url = try XCTUnwrap(RemoteURLSessionWebSocket.makeURL(
            baseURL: try XCTUnwrap(URL(string: "https://remote.example.test")),
            token: "token_1",
            appVersion: "1.0.40"
        ))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map {
            ($0.name, $0.value ?? "")
        })

        XCTAssertEqual(components.scheme, "wss")
        XCTAssertEqual(components.path, "/ws/v1/mac")
        XCTAssertEqual(items["token"], "token_1")
        XCTAssertEqual(items["app_version"], "1.0.40")
        XCTAssertEqual(items["protocol_version"], "1")
        XCTAssertEqual(
            Set(items["features"]?.split(separator: ",").map(String.init) ?? []),
            Set([
                "session_scoped_refresh",
                "vt_snapshot",
                "quota_snapshot",
                "refresh_ack",
                "open_session_kinds",
                "quota_periods_v2",
                "skill_list",
            ])
        )
    }

    private func makeClient() -> RemoteClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RemoteClientURLProtocol.self]
        return RemoteClient(session: URLSession(configuration: configuration))
    }
}

private final class RemoteClientURLProtocol: URLProtocol, @unchecked Sendable {
    static let storage = RemoteClientURLProtocolStorage()

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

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

private final class RemoteClientURLProtocolStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    func setHandler(_ handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.withLock {
            self.handler = handler
        }
    }

    func response(for request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let handler = lock.withLock { self.handler }
        return try XCTUnwrap(handler)(request)
    }

    func reset() {
        lock.withLock {
            handler = nil
        }
    }
}

private func requestBodyData(from request: URLRequest) throws -> Data {
    if let body = request.httpBody {
        return body
    }
    let stream = try XCTUnwrap(request.httpBodyStream)
    stream.open()
    defer { stream.close() }

    var data = Data()
    let bufferSize = 1024
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
    defer { buffer.deallocate() }

    while stream.hasBytesAvailable {
        let read = stream.read(buffer, maxLength: bufferSize)
        if read < 0 {
            throw stream.streamError ?? RemoteClientTestError.unreadableBody
        }
        if read == 0 {
            break
        }
        data.append(buffer, count: read)
    }
    return data
}

private enum RemoteClientTestError: Error {
    case unreadableBody
}
