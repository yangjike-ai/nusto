# Nusto Heartbeat and Self-Updater Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add always-on Mac heartbeat telemetry plus a self-built, user-triggered zip updater.

**Architecture:** Add focused `Heartbeat` and `Update` modules owned by `AppModel`. `HeartbeatController` owns identity, request construction, scheduling, and update discovery; `UpdateController` owns version gating, download, hash verification, zip staging, bundle and signature verification, install state, and the explicit relaunch install flow. UI observes controller state and only shows the titlebar update button after a verified update is ready.

**Tech Stack:** Swift 5.10, SwiftUI, AppKit, URLSession, Foundation timers, CryptoKit SHA256, Security code-signing APIs, Process-based zip/helper execution, XCTest, xcodegen/xcodebuild.

---

## Source Spec

Spec: `docs/superpowers/specs/2026-05-05-nusto-heartbeat-update-design.md`

This is one integrated feature plan. Heartbeat and updater stay in separate modules, but they should ship together because heartbeat is the V1 update discovery channel and the titlebar install button depends on updater state produced from heartbeat responses.

## File Structure

Create:

- `Sources/Heartbeat/ServerConfiguration.swift`  
  Build-derived server base URL defaults and release validation helpers.
- `Sources/Heartbeat/InstallationIdentityStore.swift`  
  Application Support JSON identity persistence for `installation_id`.
- `Sources/Heartbeat/HeartbeatModels.swift`  
  Heartbeat request/response DTOs and app environment facts.
- `Sources/Heartbeat/HeartbeatClient.swift`  
  HTTP protocol plus URLSession implementation for `/api/v1/mac/heartbeat`.
- `Sources/Heartbeat/HeartbeatController.swift`  
  Timer-driven app-level heartbeat coordinator and update handoff.
- `Sources/Update/UpdateModels.swift`  
  Update description, semantic version, ready state, failure state, and state enum.
- `Sources/Update/UpdateController.swift`  
  Update validation, download orchestration, staging, and install-state publication.
- `Sources/Update/UpdateDownloadAndVerification.swift`  
  URLSession downloader, SHA256 helper, zip extractor, bundle verifier, and signature verifier.
- `Sources/Update/UpdateInstaller.swift`  
  External helper script builder and launcher for install-and-relaunch.
- `Sources/Update/UI/UpdateStatusButton.swift`  
  Compact titlebar update button and confirmation popover.
- `Tests/HeartbeatTests/ServerConfigurationTests.swift`
- `Tests/HeartbeatTests/InstallationIdentityStoreTests.swift`
- `Tests/HeartbeatTests/HeartbeatClientTests.swift`
- `Tests/HeartbeatTests/HeartbeatControllerTests.swift`
- `Tests/UpdateTests/UpdateSemanticVersionTests.swift`
- `Tests/UpdateTests/UpdateControllerTests.swift`
- `Tests/UpdateTests/UpdateDownloadAndVerificationTests.swift`
- `Tests/UpdateTests/UpdateInstallerTests.swift`
- `Tests/UpdateTests/UpdateStatusPresentationTests.swift`

Modify:

- `project.yml`  
  Add Heartbeat and Update source/test folders, add `Security.framework`, add build setting plumbing for `NUSTO_SERVER_BASE_URL`, and add a Release prebuild validation script.
- `nusto.xcodeproj/project.pbxproj`  
  Regenerate with `xcodegen generate`.
- `Sources/Settings/SettingsModel.swift`  
  Derive `Remote.serverBaseURL` from `ServerConfiguration`.
- `Tests/SettingsTests/SettingsModelTests.swift`  
  Update default server URL expectations and add injected default tests.
- `Sources/App/AppModel.swift`  
  Own `UpdateController` and `HeartbeatController`, keep heartbeat settings in sync, and start heartbeat on launch.
- `Tests/AppTests/AppModelTests.swift`  
  Keep AppModel tests isolated from live heartbeat startup.
- `Sources/Window/MainWindowController.swift`  
  Add Update titlebar item and update width calculation.
- `Sources/Settings/UI/AboutPane.swift`  
  Show lightweight heartbeat/update diagnostics.

---

### Task 1: Project Wiring and Server Base URL Defaults

**Files:**
- Create: `Tests/HeartbeatTests/ServerConfigurationTests.swift`
- Create: `Sources/Heartbeat/ServerConfiguration.swift`
- Modify: `project.yml`
- Modify: `Sources/Settings/SettingsModel.swift`
- Modify: `Tests/SettingsTests/SettingsModelTests.swift`
- Regenerate: `nusto.xcodeproj/project.pbxproj`

- [ ] **Step 1: Add Heartbeat and Update folders to the Xcode project definition**

Modify `project.yml` so the app target source list contains these new paths after `Sources/Remote/UI`:

```yaml
      - path: Sources/Heartbeat
      - path: Sources/Update
      - path: Sources/Update/UI
```

Modify the test target source list so it contains these new paths after `Tests/RemoteTests`:

```yaml
      - path: Tests/HeartbeatTests
      - path: Tests/UpdateTests
```

Add `Security.framework` beside the existing target dependencies:

```yaml
    dependencies:
      - framework: GhosttyKit.xcframework
        embed: false
      - sdk: Carbon.framework
      - sdk: Security.framework
```

Add configuration-specific server URL settings under top-level `settings`:

```yaml
settings:
  base:
    SWIFT_VERSION: "5.10"
    MACOSX_DEPLOYMENT_TARGET: "13.0"
    SWIFT_STRICT_CONCURRENCY: complete
    CLANG_ENABLE_MODULES: YES
    ENABLE_HARDENED_RUNTIME: YES
  configs:
    Debug:
      NUSTO_SERVER_BASE_URL: http://localhost:3000
    Release:
      NUSTO_SERVER_BASE_URL: ""
```

Add this Info.plist key in the app target base settings:

```yaml
        INFOPLIST_KEY_NustoServerBaseURL: $(NUSTO_SERVER_BASE_URL)
        INFOPLIST_KEY_NustoBuildConfiguration: $(CONFIGURATION)
```

Add this prebuild script to the app target:

```yaml
    preBuildScripts:
      - name: Validate Release Server Base URL
        script: |
          if [ "$CONFIGURATION" = "Release" ] && [ -z "$NUSTO_SERVER_BASE_URL" ]; then
            echo "error: NUSTO_SERVER_BASE_URL must be set for Release builds"
            exit 1
          fi
```

- [ ] **Step 2: Create failing server configuration tests**

Create `Tests/HeartbeatTests/ServerConfigurationTests.swift`:

```swift
import XCTest
@testable import Nusto

final class ServerConfigurationTests: XCTestCase {
    func testDebugUsesLocalhostWhenInjectedValueIsEmpty() throws {
        let url = try ServerConfiguration.defaultRemoteServerBaseURL(
            infoDictionaryValue: "",
            configurationName: "Debug"
        )

        XCTAssertEqual(url, "http://localhost:3000")
    }

    func testDebugUsesInjectedValueWhenPresent() throws {
        let url = try ServerConfiguration.defaultRemoteServerBaseURL(
            infoDictionaryValue: "https://dev.example.test",
            configurationName: "Debug"
        )

        XCTAssertEqual(url, "https://dev.example.test")
    }

    func testReleaseThrowsWhenInjectedValueIsMissing() {
        XCTAssertThrowsError(try ServerConfiguration.defaultRemoteServerBaseURL(
            infoDictionaryValue: "",
            configurationName: "Release"
        )) { error in
            XCTAssertEqual(error as? ServerConfigurationError, .missingReleaseServerBaseURL)
        }
    }

    func testReleaseUsesInjectedValueWhenPresent() throws {
        let url = try ServerConfiguration.defaultRemoteServerBaseURL(
            infoDictionaryValue: "https://api.example.test",
            configurationName: "Release"
        )

        XCTAssertEqual(url, "https://api.example.test")
    }
}
```

- [ ] **Step 3: Regenerate the Xcode project and run the failing configuration tests**

Run:

```bash
xcodegen generate
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/ServerConfigurationTests
```

Expected: FAIL at compile time because `ServerConfiguration` does not exist.

- [ ] **Step 4: Implement `ServerConfiguration`**

Create `Sources/Heartbeat/ServerConfiguration.swift`:

```swift
import Foundation

enum ServerConfigurationError: LocalizedError, Equatable {
    case missingReleaseServerBaseURL

    var errorDescription: String? {
        switch self {
        case .missingReleaseServerBaseURL:
            "NUSTO_SERVER_BASE_URL must be set for Release builds."
        }
    }
}

enum ServerConfiguration {
    static func defaultRemoteServerBaseURL(
        infoDictionaryValue: String?,
        configurationName: String
    ) throws -> String {
        let injected = (infoDictionaryValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !injected.isEmpty {
            return injected
        }
        if configurationName == "Release" {
            throw ServerConfigurationError.missingReleaseServerBaseURL
        }
        return "http://localhost:3000"
    }

    static func defaultRemoteServerBaseURL(bundle: Bundle = .main) -> String {
        let raw = bundle.object(forInfoDictionaryKey: "NustoServerBaseURL") as? String
        let configuration = bundle.object(forInfoDictionaryKey: "NustoBuildConfiguration") as? String
            ?? "Debug"
        return (try? defaultRemoteServerBaseURL(
            infoDictionaryValue: raw,
            configurationName: configuration
        )) ?? "http://localhost:3000"
    }
}
```

- [ ] **Step 5: Use server configuration in remote defaults**

Modify `SettingsModel.Remote.defaults` in `Sources/Settings/SettingsModel.swift` so it reads:

```swift
static var defaults: Remote {
    Remote(
        enabled: false,
        serverBaseURL: ServerConfiguration.defaultRemoteServerBaseURL(),
        deviceLabel: Host.current().localizedName ?? "nusto Mac",
        macDeviceId: nil,
        macAccessToken: nil
    )
}
```

Update `Tests/SettingsTests/SettingsModelTests.swift` default expectation to continue expecting `http://localhost:3000` in Debug:

```swift
func testDefaultSettings_hasRemoteDisabledForLocalDevelopment() {
    let s = SettingsModel.defaults
    XCTAssertFalse(s.remote.enabled)
    XCTAssertEqual(s.remote.serverBaseURL, "http://localhost:3000")
    XCTAssertFalse(s.remote.deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    XCTAssertNil(s.remote.macDeviceId)
    XCTAssertNil(s.remote.macAccessToken)
}
```

- [ ] **Step 6: Run configuration and settings tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/ServerConfigurationTests \
       -only-testing:nustoTests/SettingsModelTests
```

Expected: PASS.

- [ ] **Step 7: Commit project wiring**

```bash
git add project.yml nusto.xcodeproj/project.pbxproj \
  Sources/Heartbeat/ServerConfiguration.swift \
  Tests/HeartbeatTests/ServerConfigurationTests.swift \
  Sources/Settings/SettingsModel.swift \
  Tests/SettingsTests/SettingsModelTests.swift
git commit -m "feat(heartbeat): configure cloud base URL defaults"
```

---

### Task 2: Installation Identity Store

**Files:**
- Create: `Tests/HeartbeatTests/InstallationIdentityStoreTests.swift`
- Create: `Sources/Heartbeat/InstallationIdentityStore.swift`

- [ ] **Step 1: Write failing identity store tests**

Create `Tests/HeartbeatTests/InstallationIdentityStoreTests.swift`:

```swift
import XCTest
@testable import Nusto

final class InstallationIdentityStoreTests: XCTestCase {
    func testGetOrCreateGeneratesInstPrefixedId() throws {
        let dir = try makeTempDirectory()
        let store = InstallationIdentityStore(directory: dir)

        let id = try store.getOrCreateInstallationID()

        XCTAssertTrue(id.hasPrefix("inst_"))
        XCTAssertGreaterThan(id.count, 10)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("installation.json").path))
    }

    func testGetOrCreatePersistsExistingId() throws {
        let dir = try makeTempDirectory()
        let first = InstallationIdentityStore(directory: dir)
        let id = try first.getOrCreateInstallationID()
        let second = InstallationIdentityStore(directory: dir)

        XCTAssertEqual(try second.getOrCreateInstallationID(), id)
    }

    func testCorruptJSONIsReplacedWithNewId() throws {
        let dir = try makeTempDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("installation.json")
        try Data("not-json".utf8).write(to: file)

        let id = try InstallationIdentityStore(directory: dir).getOrCreateInstallationID()

        XCTAssertTrue(id.hasPrefix("inst_"))
        let data = try Data(contentsOf: file)
        let decoded = try JSONDecoder().decode(InstallationIdentityRecord.self, from: data)
        XCTAssertEqual(decoded.installationId, id)
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-installation-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
```

- [ ] **Step 2: Run the failing identity tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/InstallationIdentityStoreTests
```

Expected: FAIL at compile time because `InstallationIdentityStore` and `InstallationIdentityRecord` do not exist.

- [ ] **Step 3: Implement the identity store**

Create `Sources/Heartbeat/InstallationIdentityStore.swift`:

```swift
import Foundation

struct InstallationIdentityRecord: Codable, Equatable {
    let installationId: String
    let createdAt: Date
}

struct InstallationIdentityStore {
    private let fileURL: URL
    private let dateProvider: () -> Date
    private let idProvider: () -> String

    init(
        directory: URL = InstallationIdentityStore.defaultDirectory(),
        dateProvider: @escaping () -> Date = Date.init,
        idProvider: @escaping () -> String = { "inst_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())" }
    ) {
        self.fileURL = directory.appendingPathComponent("installation.json")
        self.dateProvider = dateProvider
        self.idProvider = idProvider
    }

    func getOrCreateInstallationID() throws -> String {
        if let data = try? Data(contentsOf: fileURL),
           let record = try? JSONDecoder.installationIdentity.decode(InstallationIdentityRecord.self, from: data),
           !record.installationId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return record.installationId
        }

        let record = InstallationIdentityRecord(installationId: idProvider(), createdAt: dateProvider())
        try save(record)
        return record.installationId
    }

    private func save(_ record: InstallationIdentityRecord) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder.installationIdentity
        let data = try encoder.encode(record)
        try data.write(to: fileURL, options: .atomic)
    }

    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Nusto", isDirectory: true)
    }
}

private extension JSONEncoder {
    static var installationIdentity: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var installationIdentity: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
```

- [ ] **Step 4: Run identity tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/InstallationIdentityStoreTests
```

Expected: PASS.

- [ ] **Step 5: Commit identity persistence**

```bash
git add Sources/Heartbeat/InstallationIdentityStore.swift Tests/HeartbeatTests/InstallationIdentityStoreTests.swift
git commit -m "feat(heartbeat): persist installation identity"
```

---

### Task 3: Heartbeat Protocol Models and HTTP Client

**Files:**
- Create: `Tests/HeartbeatTests/HeartbeatClientTests.swift`
- Create: `Sources/Heartbeat/HeartbeatModels.swift`
- Create: `Sources/Heartbeat/HeartbeatClient.swift`

- [ ] **Step 1: Write failing heartbeat client tests**

Create `Tests/HeartbeatTests/HeartbeatClientTests.swift`:

```swift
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
```

- [ ] **Step 2: Run the failing heartbeat client tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/HeartbeatClientTests
```

Expected: FAIL at compile time because heartbeat DTOs and `HeartbeatClient` do not exist.

- [ ] **Step 3: Add heartbeat DTOs**

Create `Sources/Heartbeat/HeartbeatModels.swift`:

```swift
import Foundation

struct HeartbeatRequest: Codable, Equatable {
    let protocolVersion: Int
    let installationId: String
    let macDeviceId: String?
    let appVersion: String
    let buildNumber: String?
    let platform: String
    let arch: String
    let channel: String
    let osVersion: String?
    let locale: String?
    let timezone: String?
    let features: HeartbeatFeatures?
    let metadata: [String: String]
}

struct HeartbeatFeatures: Codable, Equatable {
    let remotePairing: Bool
    let releaseCheck: Bool
}

struct HeartbeatResponse: Codable, Equatable {
    let serverTime: String
    let heartbeatIntervalSeconds: Int
    let update: HeartbeatUpdate
}

enum HeartbeatUpdate: Codable, Equatable {
    case noneAvailable
    case available(HeartbeatUpdateInfo)

    private enum CodingKeys: String, CodingKey {
        case updateAvailable
        case version
        case downloadUrl
        case sha256
        case mandatory
        case minSupportedVersion
        case notes
        case publishedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let available = try c.decode(Bool.self, forKey: .updateAvailable)
        guard available else {
            self = .noneAvailable
            return
        }
        self = .available(HeartbeatUpdateInfo(
            version: try c.decodeIfPresent(String.self, forKey: .version),
            downloadUrl: try c.decodeIfPresent(String.self, forKey: .downloadUrl),
            sha256: try c.decodeIfPresent(String.self, forKey: .sha256),
            mandatory: try c.decodeIfPresent(Bool.self, forKey: .mandatory) ?? false,
            minSupportedVersion: try c.decodeIfPresent(String.self, forKey: .minSupportedVersion),
            notes: try c.decodeIfPresent(String.self, forKey: .notes),
            publishedAt: try c.decodeIfPresent(String.self, forKey: .publishedAt)
        ))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .noneAvailable:
            try c.encode(false, forKey: .updateAvailable)
        case .available(let update):
            try c.encode(true, forKey: .updateAvailable)
            try c.encodeIfPresent(update.version, forKey: .version)
            try c.encodeIfPresent(update.downloadUrl, forKey: .downloadUrl)
            try c.encodeIfPresent(update.sha256, forKey: .sha256)
            try c.encode(update.mandatory, forKey: .mandatory)
            try c.encodeIfPresent(update.minSupportedVersion, forKey: .minSupportedVersion)
            try c.encodeIfPresent(update.notes, forKey: .notes)
            try c.encodeIfPresent(update.publishedAt, forKey: .publishedAt)
        }
    }
}

struct HeartbeatUpdateInfo: Codable, Equatable {
    let version: String?
    let downloadUrl: String?
    let sha256: String?
    let mandatory: Bool
    let minSupportedVersion: String?
    let notes: String?
    let publishedAt: String?
}

struct HeartbeatEnvironment: Equatable {
    let appVersion: String
    let buildNumber: String?
    let platform: String
    let arch: String
    let channel: String
    let osVersion: String?
    let locale: String?
    let timezone: String?

    static func live(bundle: Bundle = .main) -> HeartbeatEnvironment {
        let info = bundle.infoDictionary
        return HeartbeatEnvironment(
            appVersion: info?["CFBundleShortVersionString"] as? String ?? "dev",
            buildNumber: info?["CFBundleVersion"] as? String,
            platform: "macos",
            arch: RuntimeArchitecture.current,
            channel: info?["NustoReleaseChannel"] as? String ?? "stable",
            osVersion: ProcessInfo.processInfo.operatingSystemVersion.nustoDisplayString,
            locale: Locale.current.identifier,
            timezone: TimeZone.current.identifier
        )
    }
}

enum RuntimeArchitecture {
    static var current: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }
}

private extension OperatingSystemVersion {
    var nustoDisplayString: String {
        "\(majorVersion).\(minorVersion).\(patchVersion)"
    }
}
```

- [ ] **Step 4: Implement heartbeat client**

Create `Sources/Heartbeat/HeartbeatClient.swift`:

```swift
import Foundation

protocol HeartbeatClientProtocol: Sendable {
    func sendHeartbeat(baseURL: URL, token: String?, request: HeartbeatRequest) async throws -> HeartbeatResponse
}

final class HeartbeatClient: HeartbeatClientProtocol, @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func sendHeartbeat(baseURL: URL, token: String?, request body: HeartbeatRequest) async throws -> HeartbeatResponse {
        guard let url = URL(string: "/api/v1/mac/heartbeat", relativeTo: baseURL) else {
            throw RemoteClientError.invalidBaseURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        }
        request.httpBody = try JSONEncoder.remoteProtocol.encode(body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw RemoteClientError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            if let envelope = try? JSONDecoder.remoteProtocol.decode(RemoteEnvelope<HeartbeatResponse>.self, from: data),
               let error = envelope.error {
                throw RemoteClientError.remoteError(error.code, error.message)
            }
            throw RemoteClientError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        let envelope = try JSONDecoder.remoteProtocol.decode(RemoteEnvelope<HeartbeatResponse>.self, from: data)
        guard envelope.ok, let payload = envelope.data else {
            throw RemoteClientError.invalidResponse
        }
        return payload
    }
}
```

- [ ] **Step 5: Run heartbeat client tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/HeartbeatClientTests
```

Expected: PASS.

- [ ] **Step 6: Commit heartbeat protocol client**

```bash
git add Sources/Heartbeat/HeartbeatModels.swift Sources/Heartbeat/HeartbeatClient.swift Tests/HeartbeatTests/HeartbeatClientTests.swift
git commit -m "feat(heartbeat): add heartbeat protocol client"
```

---

### Task 4: Heartbeat Controller Scheduling and Update Handoff

**Files:**
- Create: `Tests/HeartbeatTests/HeartbeatControllerTests.swift`
- Create: `Sources/Heartbeat/HeartbeatController.swift`

- [ ] **Step 1: Write failing controller tests**

Create `Tests/HeartbeatTests/HeartbeatControllerTests.swift`:

```swift
import XCTest
@testable import Nusto

@MainActor
final class HeartbeatControllerTests: XCTestCase {
    func testStartSchedulesImmediateHeartbeat() {
        let scheduler = FakeHeartbeatScheduler()
        let controller = HeartbeatController(
            client: FakeHeartbeatClient(),
            identityStore: InstallationIdentityStore(directory: tempDir(), idProvider: { "inst_test" }),
            environmentProvider: { .fixture },
            scheduler: scheduler,
            updateSink: FakeHeartbeatUpdateSink()
        )

        controller.start(settings: .defaults)

        XCTAssertEqual(scheduler.scheduledDelays, [0])
    }

    func testHeartbeatBuildsAnonymousRequestAndReschedulesDefaultInterval() async {
        let scheduler = FakeHeartbeatScheduler()
        let client = FakeHeartbeatClient()
        let controller = HeartbeatController(
            client: client,
            identityStore: InstallationIdentityStore(directory: tempDir(), idProvider: { "inst_test" }),
            environmentProvider: { .fixture },
            scheduler: scheduler,
            updateSink: FakeHeartbeatUpdateSink()
        )
        controller.start(settings: .defaults)

        await scheduler.fireLast()

        XCTAssertEqual(client.requests.count, 1)
        XCTAssertNil(client.tokens[0])
        XCTAssertEqual(client.requests[0].installationId, "inst_test")
        XCTAssertNil(client.requests[0].macDeviceId)
        XCTAssertEqual(scheduler.scheduledDelays, [0, 3600])
    }

    func testHeartbeatUsesTokenAndMacDeviceIdWhenRegistered() async {
        let scheduler = FakeHeartbeatScheduler()
        let client = FakeHeartbeatClient()
        var settings = SettingsModel.Remote.defaults
        settings.macDeviceId = "mac_123"
        settings.macAccessToken = "token_123"
        let controller = HeartbeatController(
            client: client,
            identityStore: InstallationIdentityStore(directory: tempDir(), idProvider: { "inst_test" }),
            environmentProvider: { .fixture },
            scheduler: scheduler,
            updateSink: FakeHeartbeatUpdateSink()
        )

        controller.start(settings: settings)
        await scheduler.fireLast()

        XCTAssertEqual(client.tokens[0], "token_123")
        XCTAssertEqual(client.requests[0].macDeviceId, "mac_123")
    }

    func testHeartbeatAppliesServerInterval() async {
        let scheduler = FakeHeartbeatScheduler()
        let client = FakeHeartbeatClient(response: HeartbeatResponse(
            serverTime: "2026-05-05T10:00:00.000Z",
            heartbeatIntervalSeconds: 120,
            update: .noneAvailable
        ))
        let controller = HeartbeatController(
            client: client,
            identityStore: InstallationIdentityStore(directory: tempDir(), idProvider: { "inst_test" }),
            environmentProvider: { .fixture },
            scheduler: scheduler,
            updateSink: FakeHeartbeatUpdateSink()
        )

        controller.start(settings: .defaults)
        await scheduler.fireLast()

        XCTAssertEqual(controller.latestIntervalSeconds, 120)
        XCTAssertEqual(scheduler.scheduledDelays, [0, 120])
    }

    func testHeartbeatPassesAvailableUpdateToSink() async {
        let scheduler = FakeHeartbeatScheduler()
        let sink = FakeHeartbeatUpdateSink()
        let update = HeartbeatUpdateInfo(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto.zip",
            sha256: "abc",
            mandatory: false,
            minSupportedVersion: "0.1.0",
            notes: "Notes",
            publishedAt: "2026-05-05T09:00:00.000Z"
        )
        let client = FakeHeartbeatClient(response: HeartbeatResponse(
            serverTime: "2026-05-05T10:00:00.000Z",
            heartbeatIntervalSeconds: 3600,
            update: .available(update)
        ))
        let controller = HeartbeatController(
            client: client,
            identityStore: InstallationIdentityStore(directory: tempDir(), idProvider: { "inst_test" }),
            environmentProvider: { .fixture },
            scheduler: scheduler,
            updateSink: sink
        )

        controller.start(settings: .defaults)
        await scheduler.fireLast()

        XCTAssertEqual(sink.receivedUpdates, [update])
    }

    private func tempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nusto-heartbeat-\(UUID())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

private extension HeartbeatEnvironment {
    static let fixture = HeartbeatEnvironment(
        appVersion: "0.1.0",
        buildNumber: "42",
        platform: "macos",
        arch: "arm64",
        channel: "stable",
        osVersion: "14.5.0",
        locale: "zh-Hans-CN",
        timezone: "Asia/Shanghai"
    )
}

private final class FakeHeartbeatClient: HeartbeatClientProtocol, @unchecked Sendable {
    var requests: [HeartbeatRequest] = []
    var tokens: [String?] = []
    var response: HeartbeatResponse

    init(response: HeartbeatResponse = HeartbeatResponse(
        serverTime: "2026-05-05T10:00:00.000Z",
        heartbeatIntervalSeconds: 3600,
        update: .noneAvailable
    )) {
        self.response = response
    }

    func sendHeartbeat(baseURL: URL, token: String?, request: HeartbeatRequest) async throws -> HeartbeatResponse {
        requests.append(request)
        tokens.append(token)
        return response
    }
}

@MainActor
private final class FakeHeartbeatScheduler: HeartbeatScheduling {
    var scheduledDelays: [TimeInterval] = []
    private var action: (() -> Void)?

    func schedule(after delay: TimeInterval, action: @escaping @MainActor () -> Void) {
        scheduledDelays.append(delay)
        self.action = action
    }

    func cancel() {
        action = nil
    }

    func fireLast() async {
        action?()
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}

private final class FakeHeartbeatUpdateSink: HeartbeatUpdateSink {
    var receivedUpdates: [HeartbeatUpdateInfo] = []

    func heartbeatDidFindUpdate(_ update: HeartbeatUpdateInfo) {
        receivedUpdates.append(update)
    }
}
```

- [ ] **Step 2: Run the failing controller tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/HeartbeatControllerTests
```

Expected: FAIL at compile time because `HeartbeatController`, `HeartbeatScheduling`, and `HeartbeatUpdateSink` do not exist.

- [ ] **Step 3: Implement heartbeat scheduling**

Create `Sources/Heartbeat/HeartbeatController.swift`:

```swift
import Combine
import Foundation

@MainActor
protocol HeartbeatScheduling: AnyObject {
    func schedule(after delay: TimeInterval, action: @escaping @MainActor () -> Void)
    func cancel()
}

protocol HeartbeatUpdateSink: AnyObject {
    func heartbeatDidFindUpdate(_ update: HeartbeatUpdateInfo)
}

@MainActor
final class HeartbeatController: ObservableObject {
    @Published private(set) var latestServerTime: String?
    @Published private(set) var latestError: String?
    @Published private(set) var latestIntervalSeconds: Int = 3600

    private let client: HeartbeatClientProtocol
    private let identityStore: InstallationIdentityStore
    private let environmentProvider: () -> HeartbeatEnvironment
    private let scheduler: HeartbeatScheduling
    private weak var updateSink: HeartbeatUpdateSink?
    private var settings: SettingsModel.Remote = .defaults
    private var inFlightTask: Task<Void, Never>?

    init(
        client: HeartbeatClientProtocol = HeartbeatClient(),
        identityStore: InstallationIdentityStore = InstallationIdentityStore(),
        environmentProvider: @escaping () -> HeartbeatEnvironment = { .live() },
        scheduler: HeartbeatScheduling = TimerHeartbeatScheduler(),
        updateSink: HeartbeatUpdateSink?
    ) {
        self.client = client
        self.identityStore = identityStore
        self.environmentProvider = environmentProvider
        self.scheduler = scheduler
        self.updateSink = updateSink
    }

    deinit {
        inFlightTask?.cancel()
        Task { @MainActor [scheduler] in scheduler.cancel() }
    }

    func start(settings: SettingsModel.Remote) {
        self.settings = settings
        schedule(after: 0)
    }

    func apply(settings: SettingsModel.Remote) {
        self.settings = settings
    }

    private func schedule(after delay: TimeInterval) {
        scheduler.cancel()
        scheduler.schedule(after: delay) { [weak self] in
            guard let self else { return }
            self.inFlightTask = Task { @MainActor in
                await self.performHeartbeat()
            }
        }
    }

    private func performHeartbeat() async {
        do {
            guard let baseURL = URL(string: settings.serverBaseURL) else {
                throw RemoteClientError.invalidBaseURL
            }
            let request = try makeRequest()
            let response = try await client.sendHeartbeat(
                baseURL: baseURL,
                token: settings.macAccessToken,
                request: request
            )
            latestServerTime = response.serverTime
            latestError = nil
            latestIntervalSeconds = clampedInterval(response.heartbeatIntervalSeconds)
            if case .available(let update) = response.update {
                updateSink?.heartbeatDidFindUpdate(update)
            }
        } catch {
            latestError = error.localizedDescription
        }
        schedule(after: TimeInterval(latestIntervalSeconds))
    }

    private func makeRequest() throws -> HeartbeatRequest {
        let env = environmentProvider()
        return HeartbeatRequest(
            protocolVersion: 1,
            installationId: try identityStore.getOrCreateInstallationID(),
            macDeviceId: settings.macDeviceId,
            appVersion: env.appVersion,
            buildNumber: env.buildNumber,
            platform: env.platform,
            arch: env.arch,
            channel: env.channel,
            osVersion: env.osVersion,
            locale: env.locale,
            timezone: env.timezone,
            features: HeartbeatFeatures(remotePairing: true, releaseCheck: true),
            metadata: [:]
        )
    }

    private func clampedInterval(_ value: Int) -> Int {
        min(max(value, 60), 86_400)
    }
}

@MainActor
final class TimerHeartbeatScheduler: HeartbeatScheduling {
    private var timer: Timer?

    func schedule(after delay: TimeInterval, action: @escaping @MainActor () -> Void) {
        cancel()
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in
            Task { @MainActor in action() }
        }
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
    }
}
```

- [ ] **Step 4: Run heartbeat controller tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/HeartbeatControllerTests
```

Expected: PASS.

- [ ] **Step 5: Commit heartbeat controller**

```bash
git add Sources/Heartbeat/HeartbeatController.swift Tests/HeartbeatTests/HeartbeatControllerTests.swift
git commit -m "feat(heartbeat): schedule recurring heartbeats"
```

---

### Task 5: Update Versioning, State, and Controller Validation

**Files:**
- Create: `Tests/UpdateTests/UpdateSemanticVersionTests.swift`
- Create: `Tests/UpdateTests/UpdateControllerTests.swift`
- Create: `Sources/Update/UpdateModels.swift`
- Create: `Sources/Update/UpdateController.swift`

- [ ] **Step 1: Write failing semantic version tests**

Create `Tests/UpdateTests/UpdateSemanticVersionTests.swift`:

```swift
import XCTest
@testable import Nusto

final class UpdateSemanticVersionTests: XCTestCase {
    func testComparesDottedVersionsNumerically() {
        XCTAssertTrue(UpdateSemanticVersion("0.2.0") > UpdateSemanticVersion("0.1.9"))
        XCTAssertTrue(UpdateSemanticVersion("1.0.0") > UpdateSemanticVersion("0.9.9"))
        XCTAssertFalse(UpdateSemanticVersion("0.1.0") > UpdateSemanticVersion("0.1.0"))
        XCTAssertFalse(UpdateSemanticVersion("0.1.0") > UpdateSemanticVersion("0.2.0"))
    }

    func testMissingComponentsDefaultToZero() {
        XCTAssertEqual(UpdateSemanticVersion("0.2"), UpdateSemanticVersion("0.2.0"))
    }

    func testInvalidVersionsSortBelowValidVersions() {
        XCTAssertTrue(UpdateSemanticVersion("0.2.0") > UpdateSemanticVersion("dev"))
        XCTAssertFalse(UpdateSemanticVersion("dev") > UpdateSemanticVersion("0.2.0"))
    }
}
```

- [ ] **Step 2: Write failing update controller tests**

Create `Tests/UpdateTests/UpdateControllerTests.swift`:

```swift
import XCTest
@testable import Nusto

@MainActor
final class UpdateControllerTests: XCTestCase {
    func testIgnoresSameOrOlderVersion() async {
        let env = makeEnvironment()
        let controller = UpdateController(environment: env)

        await controller.processHeartbeatUpdate(.update(version: "0.1.0"))

        XCTAssertEqual(controller.state, .idle)
        XCTAssertTrue(env.downloader.downloadedURLs.isEmpty)
    }

    func testRejectsNonHTTPSDownloadURL() async {
        let env = makeEnvironment()
        let controller = UpdateController(environment: env)

        await controller.processHeartbeatUpdate(.update(downloadURL: "http://downloads.example.test/nusto.zip"))

        XCTAssertEqual(controller.state, .failed(.invalidDownloadURL))
    }

    func testRejectsMissingSHA256() async {
        let env = makeEnvironment()
        let controller = UpdateController(environment: env)

        await controller.processHeartbeatUpdate(.update(sha256: nil))

        XCTAssertEqual(controller.state, .failed(.missingSHA256))
    }

    func testRejectsSHA256Mismatch() async {
        let env = makeEnvironment()
        env.hasher.digest = "wrong"
        let controller = UpdateController(environment: env)

        await controller.processHeartbeatUpdate(.update())

        XCTAssertEqual(controller.state, .failed(.sha256Mismatch))
    }

    func testRejectsBundleIDMismatch() async {
        let env = makeEnvironment()
        env.bundleVerifier.result = .failure(.bundleIDMismatch)
        let controller = UpdateController(environment: env)

        await controller.processHeartbeatUpdate(.update())

        XCTAssertEqual(controller.state, .failed(.bundleIDMismatch))
    }

    func testRejectsSignatureMismatch() async {
        let env = makeEnvironment()
        env.signatureVerifier.result = .failure(.signatureMismatch)
        let controller = UpdateController(environment: env)

        await controller.processHeartbeatUpdate(.update())

        XCTAssertEqual(controller.state, .failed(.signatureMismatch))
    }

    func testReadyAfterAllValidationPasses() async {
        let env = makeEnvironment()
        let controller = UpdateController(environment: env)

        await controller.processHeartbeatUpdate(.update())

        guard case .readyToInstall(let ready) = controller.state else {
            XCTFail("Expected ready update")
            return
        }
        XCTAssertEqual(ready.currentVersion, "0.1.0")
        XCTAssertEqual(ready.targetVersion, "0.2.0")
        XCTAssertEqual(ready.notes, "Release notes")
        XCTAssertEqual(ready.stagedAppURL, env.archiveExtractor.appURL)
    }

    private func makeEnvironment() -> FakeUpdateEnvironment {
        FakeUpdateEnvironment()
    }
}

private extension HeartbeatUpdateInfo {
    static func update(
        version: String? = "0.2.0",
        downloadURL: String? = "https://downloads.example.test/nusto.zip",
        sha256: String? = "abc123"
    ) -> HeartbeatUpdateInfo {
        HeartbeatUpdateInfo(
            version: version,
            downloadUrl: downloadURL,
            sha256: sha256,
            mandatory: false,
            minSupportedVersion: "0.1.0",
            notes: "Release notes",
            publishedAt: "2026-05-05T09:00:00.000Z"
        )
    }
}

@MainActor
private final class FakeUpdateEnvironment: UpdateControllerEnvironment {
    let downloader = FakeUpdateDownloader()
    let hasher = FakeUpdateHasher()
    let archiveExtractor = FakeUpdateArchiveExtractor()
    let bundleVerifier = FakeUpdateBundleVerifier()
    let signatureVerifier = FakeUpdateSignatureVerifier()
    let installer = FakeUpdateInstaller()
    let currentVersion = "0.1.0"
    let currentBundleID = "com.nusto.app"
    let currentSigningRequirement = UpdateSigningRequirement(teamID: "TEAM123", commonName: nil)
}

private final class FakeUpdateDownloader: UpdateDownloading {
    var downloadedURLs: [URL] = []
    let downloadedZipURL = URL(fileURLWithPath: "/tmp/nusto-download.zip")

    func download(from url: URL) async throws -> URL {
        downloadedURLs.append(url)
        return downloadedZipURL
    }
}

private final class FakeUpdateHasher: UpdateHashing {
    var digest = "abc123"

    func sha256Hex(of fileURL: URL) throws -> String {
        digest
    }
}

private final class FakeUpdateArchiveExtractor: UpdateArchiveExtracting {
    let appURL = URL(fileURLWithPath: "/tmp/Nusto.app")

    func extractApp(from zipURL: URL, version: String) throws -> URL {
        appURL
    }
}

private final class FakeUpdateBundleVerifier: UpdateBundleVerifying {
    var result: Result<Void, UpdateFailure> = .success(())

    func verifyBundle(at appURL: URL, expectedBundleID: String) throws {
        try result.get()
    }
}

private final class FakeUpdateSignatureVerifier: UpdateSignatureVerifying {
    var result: Result<Void, UpdateFailure> = .success(())

    func verifySignature(at appURL: URL, requirement: UpdateSigningRequirement) throws {
        try result.get()
    }
}

private final class FakeUpdateInstaller: UpdateInstalling {
    func installAndRelaunch(ready: UpdateReady) throws {}
}
```

- [ ] **Step 3: Run failing update model tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/UpdateSemanticVersionTests \
       -only-testing:nustoTests/UpdateControllerTests
```

Expected: FAIL at compile time because update types do not exist.

- [ ] **Step 4: Add update models**

Create `Sources/Update/UpdateModels.swift`:

```swift
import Foundation

struct UpdateSemanticVersion: Comparable, Equatable {
    private let parts: [Int]
    private let valid: Bool

    init(_ raw: String) {
        let split = raw.split(separator: ".").map(String.init)
        let parsed = split.map(Int.init)
        self.valid = !split.isEmpty && parsed.allSatisfy { $0 != nil }
        var values = parsed.map { $0 ?? 0 }
        while values.count < 3 {
            values.append(0)
        }
        self.parts = values
    }

    static func < (lhs: UpdateSemanticVersion, rhs: UpdateSemanticVersion) -> Bool {
        if lhs.valid != rhs.valid {
            return !lhs.valid && rhs.valid
        }
        return lhs.parts.lexicographicallyPrecedes(rhs.parts)
    }
}

enum UpdateState: Equatable {
    case idle
    case downloading(version: String)
    case verifying(version: String)
    case readyToInstall(UpdateReady)
    case installing(version: String)
    case failed(UpdateFailure)
}

struct UpdateReady: Equatable {
    let currentVersion: String
    let targetVersion: String
    let notes: String?
    let mandatory: Bool
    let minSupportedVersion: String?
    let stagedAppURL: URL
    let publishedAt: String?
}

enum UpdateFailure: LocalizedError, Equatable {
    case missingVersion
    case invalidDownloadURL
    case missingSHA256
    case sha256Mismatch
    case downloadFailed(String)
    case extractionFailed(String)
    case bundleIDMismatch
    case invalidBundle
    case signatureMismatch
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingVersion: "Update version is missing."
        case .invalidDownloadURL: "Update download URL must use HTTPS."
        case .missingSHA256: "Update checksum is missing."
        case .sha256Mismatch: "Update checksum does not match."
        case .downloadFailed(let message): "Update download failed: \(message)"
        case .extractionFailed(let message): "Update extraction failed: \(message)"
        case .bundleIDMismatch: "Update bundle id does not match Nusto."
        case .invalidBundle: "Update bundle is invalid."
        case .signatureMismatch: "Update signature does not match Nusto."
        case .installFailed(let message): "Update install failed: \(message)"
        }
    }
}

struct UpdateSigningRequirement: Equatable {
    let teamID: String?
    let commonName: String?
}
```

- [ ] **Step 5: Add update controller protocols and implementation**

Create `Sources/Update/UpdateController.swift`:

```swift
import Combine
import Foundation

@MainActor
protocol UpdateControllerEnvironment: AnyObject {
    var downloader: UpdateDownloading { get }
    var hasher: UpdateHashing { get }
    var archiveExtractor: UpdateArchiveExtracting { get }
    var bundleVerifier: UpdateBundleVerifying { get }
    var signatureVerifier: UpdateSignatureVerifying { get }
    var installer: UpdateInstalling { get }
    var currentVersion: String { get }
    var currentBundleID: String { get }
    var currentSigningRequirement: UpdateSigningRequirement { get }
}

protocol UpdateDownloading: AnyObject {
    func download(from url: URL) async throws -> URL
}

protocol UpdateHashing: AnyObject {
    func sha256Hex(of fileURL: URL) throws -> String
}

protocol UpdateArchiveExtracting: AnyObject {
    func extractApp(from zipURL: URL, version: String) throws -> URL
}

protocol UpdateBundleVerifying: AnyObject {
    func verifyBundle(at appURL: URL, expectedBundleID: String) throws
}

protocol UpdateSignatureVerifying: AnyObject {
    func verifySignature(at appURL: URL, requirement: UpdateSigningRequirement) throws
}

protocol UpdateInstalling: AnyObject {
    func installAndRelaunch(ready: UpdateReady) throws
}

@MainActor
final class UpdateController: ObservableObject, HeartbeatUpdateSink {
    @Published private(set) var state: UpdateState = .idle

    private let environment: UpdateControllerEnvironment
    private var handledVersions: Set<String> = []

    init(environment: UpdateControllerEnvironment) {
        self.environment = environment
    }

    nonisolated func heartbeatDidFindUpdate(_ update: HeartbeatUpdateInfo) {
        Task { @MainActor in
            await self.processHeartbeatUpdate(update)
        }
    }

    func processHeartbeatUpdate(_ update: HeartbeatUpdateInfo) async {
        guard let version = update.version, !version.isEmpty else {
            state = .failed(.missingVersion)
            return
        }
        guard UpdateSemanticVersion(version) > UpdateSemanticVersion(environment.currentVersion) else {
            return
        }
        guard !handledVersions.contains(version) else {
            return
        }
        guard let rawURL = update.downloadUrl,
              let url = URL(string: rawURL),
              url.scheme == "https" else {
            state = .failed(.invalidDownloadURL)
            return
        }
        guard let expectedSHA256 = update.sha256,
              !expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            state = .failed(.missingSHA256)
            return
        }

        handledVersions.insert(version)
        do {
            state = .downloading(version: version)
            let zipURL = try await environment.downloader.download(from: url)
            state = .verifying(version: version)
            let actualSHA256 = try environment.hasher.sha256Hex(of: zipURL)
            guard actualSHA256.caseInsensitiveCompare(expectedSHA256) == .orderedSame else {
                state = .failed(.sha256Mismatch)
                return
            }
            let appURL = try environment.archiveExtractor.extractApp(from: zipURL, version: version)
            try environment.bundleVerifier.verifyBundle(at: appURL, expectedBundleID: environment.currentBundleID)
            try environment.signatureVerifier.verifySignature(at: appURL, requirement: environment.currentSigningRequirement)
            state = .readyToInstall(UpdateReady(
                currentVersion: environment.currentVersion,
                targetVersion: version,
                notes: update.notes,
                mandatory: update.mandatory,
                minSupportedVersion: update.minSupportedVersion,
                stagedAppURL: appURL,
                publishedAt: update.publishedAt
            ))
        } catch let failure as UpdateFailure {
            state = .failed(failure)
        } catch {
            state = .failed(.downloadFailed(error.localizedDescription))
        }
    }

    func installReadyUpdate() {
        guard case .readyToInstall(let ready) = state else { return }
        do {
            state = .installing(version: ready.targetVersion)
            try environment.installer.installAndRelaunch(ready: ready)
        } catch {
            state = .failed(.installFailed(error.localizedDescription))
        }
    }
}
```

- [ ] **Step 6: Run update model tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/UpdateSemanticVersionTests \
       -only-testing:nustoTests/UpdateControllerTests
```

Expected: PASS.

- [ ] **Step 7: Commit update controller model work**

```bash
git add Sources/Update/UpdateModels.swift Sources/Update/UpdateController.swift \
  Tests/UpdateTests/UpdateSemanticVersionTests.swift Tests/UpdateTests/UpdateControllerTests.swift
git commit -m "feat(update): model update validation state"
```

---

### Task 6: Real Download, Hash, Zip, Bundle, and Signature Verification

**Files:**
- Create: `Tests/UpdateTests/UpdateDownloadAndVerificationTests.swift`
- Create: `Sources/Update/UpdateDownloadAndVerification.swift`
- Complete: `Sources/Update/UpdateController.swift`

- [ ] **Step 1: Write failing verification tests**

Create `Tests/UpdateTests/UpdateDownloadAndVerificationTests.swift`:

```swift
import XCTest
@testable import Nusto

final class UpdateDownloadAndVerificationTests: XCTestCase {
    func testSHA256HexMatchesKnownValue() throws {
        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("payload.txt")
        try Data("hello".utf8).write(to: file)

        let digest = try CryptoKitUpdateHasher().sha256Hex(of: file)

        XCTAssertEqual(digest, "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
    }

    func testBundleVerifierAcceptsMatchingBundleID() throws {
        let app = try makeFakeApp(bundleID: "com.nusto.app")

        try BundleUpdateVerifier().verifyBundle(at: app, expectedBundleID: "com.nusto.app")
    }

    func testBundleVerifierRejectsMismatchedBundleID() throws {
        let app = try makeFakeApp(bundleID: "com.other.app")

        XCTAssertThrowsError(try BundleUpdateVerifier().verifyBundle(at: app, expectedBundleID: "com.nusto.app")) { error in
            XCTAssertEqual(error as? UpdateFailure, .bundleIDMismatch)
        }
    }

    func testZipExtractorFindsSingleNustoApp() throws {
        let dir = try makeTempDirectory()
        let app = try makeFakeApp(bundleID: "com.nusto.app", root: dir.appendingPathComponent("source"))
        let zip = dir.appendingPathComponent("nusto.zip")
        try run("/usr/bin/zip", arguments: ["-qry", zip.path, app.lastPathComponent], directory: app.deletingLastPathComponent())

        let extracted = try ZipUpdateArchiveExtractor(stagingDirectory: dir.appendingPathComponent("staging"))
            .extractApp(from: zip, version: "0.2.0")

        XCTAssertEqual(extracted.lastPathComponent, "Nusto.app")
        XCTAssertTrue(FileManager.default.fileExists(atPath: extracted.appendingPathComponent("Contents/Info.plist").path))
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nusto-update-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeFakeApp(bundleID: String, root: URL? = nil) throws -> URL {
        let base = root ?? try makeTempDirectory()
        let app = base.appendingPathComponent("Nusto.app")
        let contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleName": "Nusto",
            "CFBundleExecutable": "Nusto"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        return app
    }

    private func run(_ executable: String, arguments: [String], directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}
```

- [ ] **Step 2: Run failing verification tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/UpdateDownloadAndVerificationTests
```

Expected: FAIL at compile time because the real verifier types do not exist.

- [ ] **Step 3: Implement real verification helpers**

Create `Sources/Update/UpdateDownloadAndVerification.swift`:

```swift
import CryptoKit
import Foundation
import Security

final class URLSessionUpdateDownloader: UpdateDownloading {
    private let session: URLSession
    private let downloadDirectory: URL

    init(
        session: URLSession = .shared,
        downloadDirectory: URL = UpdateDirectories.defaultDownloadsDirectory()
    ) {
        self.session = session
        self.downloadDirectory = downloadDirectory
    }

    func download(from url: URL) async throws -> URL {
        try FileManager.default.createDirectory(at: downloadDirectory, withIntermediateDirectories: true)
        let (temporaryURL, response) = try await session.download(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw UpdateFailure.downloadFailed("server returned a non-success status")
        }
        let destination = downloadDirectory.appendingPathComponent(url.lastPathComponent.isEmpty ? "nusto-update.zip" : url.lastPathComponent)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporaryURL, to: destination)
        return destination
    }
}

final class CryptoKitUpdateHasher: UpdateHashing {
    func sha256Hex(of fileURL: URL) throws -> String {
        let data = try Data(contentsOf: fileURL)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

final class ZipUpdateArchiveExtractor: UpdateArchiveExtracting {
    private let stagingDirectory: URL

    init(stagingDirectory: URL = UpdateDirectories.defaultStagingDirectory()) {
        self.stagingDirectory = stagingDirectory
    }

    func extractApp(from zipURL: URL, version: String) throws -> URL {
        let target = stagingDirectory.appendingPathComponent(version, isDirectory: true)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try runUnzip(zipURL: zipURL, destination: target)
        guard let app = findNustoApp(in: target) else {
            throw UpdateFailure.extractionFailed("zip did not contain Nusto.app")
        }
        return app
    }

    private func runUnzip(zipURL: URL, destination: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-q", zipURL.path, "-d", destination.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateFailure.extractionFailed("unzip exited with status \(process.terminationStatus)")
        }
    }

    private func findNustoApp(in directory: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for case let url as URL in enumerator where url.lastPathComponent == "Nusto.app" {
            return url
        }
        return nil
    }
}

final class BundleUpdateVerifier: UpdateBundleVerifying {
    func verifyBundle(at appURL: URL, expectedBundleID: String) throws {
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String else {
            throw UpdateFailure.invalidBundle
        }
        guard bundleID == expectedBundleID else {
            throw UpdateFailure.bundleIDMismatch
        }
    }
}

final class MacCodeSignatureVerifier: UpdateSignatureVerifying {
    static func requirementForCurrentApp(at appURL: URL) -> UpdateSigningRequirement {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else {
            return UpdateSigningRequirement(teamID: nil, commonName: nil)
        }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else {
            return UpdateSigningRequirement(teamID: nil, commonName: nil)
        }
        let teamID = dict[kSecCodeInfoTeamIdentifier as String] as? String
        let certificates = dict[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        let commonName = certificates.compactMap { SecCertificateCopySubjectSummary($0) as String? }.first
        return UpdateSigningRequirement(teamID: teamID, commonName: commonName)
    }

    func verifySignature(at appURL: URL, requirement: UpdateSigningRequirement) throws {
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode)
        guard createStatus == errSecSuccess, let staticCode else {
            throw UpdateFailure.signatureMismatch
        }
        let validityStatus = SecStaticCodeCheckValidity(staticCode, [], nil)
        guard validityStatus == errSecSuccess else {
            throw UpdateFailure.signatureMismatch
        }
        guard requirement.teamID != nil || requirement.commonName != nil else {
            return
        }
        var info: CFDictionary?
        let infoStatus = SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        guard infoStatus == errSecSuccess,
              let dict = info as? [String: Any] else {
            throw UpdateFailure.signatureMismatch
        }
        if let expectedTeamID = requirement.teamID {
            let actualTeamID = dict[kSecCodeInfoTeamIdentifier as String] as? String
            guard actualTeamID == expectedTeamID else {
                throw UpdateFailure.signatureMismatch
            }
        }
        if let expectedCommonName = requirement.commonName {
            let certificates = dict[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
            let names = certificates.compactMap { SecCertificateCopySubjectSummary($0) as String? }
            guard names.contains(expectedCommonName) else {
                throw UpdateFailure.signatureMismatch
            }
        }
    }
}

enum UpdateDirectories {
    static func defaultDownloadsDirectory() -> URL {
        defaultBaseDirectory().appendingPathComponent("Updates/Downloads", isDirectory: true)
    }

    static func defaultStagingDirectory() -> URL {
        defaultBaseDirectory().appendingPathComponent("Updates/Staging", isDirectory: true)
    }

    private static func defaultBaseDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Nusto", isDirectory: true)
    }
}
```

- [ ] **Step 4: Add the live update environment**

Append this to `Sources/Update/UpdateController.swift`:

```swift
extension UpdateController {
    convenience init() {
        self.init(environment: LiveUpdateEnvironment())
    }
}

@MainActor
final class LiveUpdateEnvironment: UpdateControllerEnvironment {
    let downloader: UpdateDownloading
    let hasher: UpdateHashing
    let archiveExtractor: UpdateArchiveExtracting
    let bundleVerifier: UpdateBundleVerifying
    let signatureVerifier: UpdateSignatureVerifying
    let installer: UpdateInstalling
    let currentVersion: String
    let currentBundleID: String
    let currentSigningRequirement: UpdateSigningRequirement

    init(bundle: Bundle = .main) {
        self.downloader = URLSessionUpdateDownloader()
        self.hasher = CryptoKitUpdateHasher()
        self.archiveExtractor = ZipUpdateArchiveExtractor()
        self.bundleVerifier = BundleUpdateVerifier()
        self.signatureVerifier = MacCodeSignatureVerifier()
        self.installer = HelperScriptUpdateInstaller()
        self.currentVersion = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        self.currentBundleID = bundle.bundleIdentifier ?? "com.nusto.app"
        self.currentSigningRequirement = MacCodeSignatureVerifier.requirementForCurrentApp(at: bundle.bundleURL)
    }
}
```

- [ ] **Step 5: Run update tests from Tasks 5 and 6**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/UpdateSemanticVersionTests \
       -only-testing:nustoTests/UpdateControllerTests \
       -only-testing:nustoTests/UpdateDownloadAndVerificationTests
```

Expected: PASS.

- [ ] **Step 6: Commit update validation**

```bash
git add Sources/Update/UpdateController.swift Sources/Update/UpdateDownloadAndVerification.swift \
  Tests/UpdateTests/UpdateDownloadAndVerificationTests.swift
git commit -m "feat(update): validate downloaded app updates"
```

---

### Task 7: User-Triggered Install and Relaunch Helper

**Files:**
- Create: `Tests/UpdateTests/UpdateInstallerTests.swift`
- Create: `Sources/Update/UpdateInstaller.swift`
- Modify: `Sources/Update/UpdateController.swift`

- [ ] **Step 1: Write failing installer tests**

Create `Tests/UpdateTests/UpdateInstallerTests.swift`:

```swift
import XCTest
@testable import Nusto

final class UpdateInstallerTests: XCTestCase {
    func testInstallScriptQuotesPathsAndRelaunchesStagedApp() {
        let script = InstallScriptBuilder.script(
            currentPID: 1234,
            currentAppURL: URL(fileURLWithPath: "/Applications/Nusto.app"),
            stagedAppURL: URL(fileURLWithPath: "/Users/quying/Library/Application Support/Nusto/Updates/Staging/0.2.0/Nusto.app")
        )

        XCTAssertTrue(script.contains("while kill -0 1234"))
        XCTAssertTrue(script.contains("rm -rf '/Applications/Nusto.app.backup'"))
        XCTAssertTrue(script.contains("mv '/Applications/Nusto.app' '/Applications/Nusto.app.backup'"))
        XCTAssertTrue(script.contains("mv '/Users/quying/Library/Application Support/Nusto/Updates/Staging/0.2.0/Nusto.app' '/Applications/Nusto.app'"))
        XCTAssertTrue(script.contains("open '/Applications/Nusto.app'"))
    }

    func testShellQuoteEscapesSingleQuotes() {
        XCTAssertEqual(InstallScriptBuilder.shellQuote("/tmp/Nusto's.app"), "'/tmp/Nusto'\\''s.app'")
    }
}
```

- [ ] **Step 2: Run failing installer tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/UpdateInstallerTests
```

Expected: FAIL at compile time because `InstallScriptBuilder` does not exist.

- [ ] **Step 3: Implement installer script builder and launcher**

Create `Sources/Update/UpdateInstaller.swift`:

```swift
import AppKit
import Foundation

enum UpdateInstallerError: LocalizedError {
    case missingCurrentAppURL

    var errorDescription: String? {
        switch self {
        case .missingCurrentAppURL:
            "Current app URL is not available."
        }
    }
}

enum InstallScriptBuilder {
    static func script(currentPID: Int32, currentAppURL: URL, stagedAppURL: URL) -> String {
        let current = shellQuote(currentAppURL.path)
        let staged = shellQuote(stagedAppURL.path)
        let backup = shellQuote(currentAppURL.path + ".backup")
        return """
        #!/bin/zsh
        set -e
        while kill -0 \(currentPID) 2>/dev/null; do
          sleep 0.2
        done
        rm -rf \(backup)
        if [ -d \(current) ]; then
          mv \(current) \(backup)
        fi
        mv \(staged) \(current)
        open \(current)
        rm -rf \(backup)
        """
    }

    static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}

final class HelperScriptUpdateInstaller: UpdateInstalling {
    private let currentAppURLProvider: () -> URL?
    private let processIDProvider: () -> Int32
    private let scriptDirectory: URL

    init(
        currentAppURLProvider: @escaping () -> URL? = { Bundle.main.bundleURL },
        processIDProvider: @escaping () -> Int32 = { ProcessInfo.processInfo.processIdentifier },
        scriptDirectory: URL = UpdateDirectories.defaultStagingDirectory()
    ) {
        self.currentAppURLProvider = currentAppURLProvider
        self.processIDProvider = processIDProvider
        self.scriptDirectory = scriptDirectory
    }

    func installAndRelaunch(ready: UpdateReady) throws {
        guard let currentAppURL = currentAppURLProvider() else {
            throw UpdateInstallerError.missingCurrentAppURL
        }
        try FileManager.default.createDirectory(at: scriptDirectory, withIntermediateDirectories: true)
        let scriptURL = scriptDirectory.appendingPathComponent("install-\(ready.targetVersion).zsh")
        let script = InstallScriptBuilder.script(
            currentPID: processIDProvider(),
            currentAppURL: currentAppURL,
            stagedAppURL: ready.stagedAppURL
        )
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [scriptURL.path]
        try process.run()
        NSApp.terminate(nil)
    }
}
```

- [ ] **Step 4: Run installer tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/UpdateInstallerTests \
       -only-testing:nustoTests/UpdateControllerTests
```

Expected: PASS.

- [ ] **Step 5: Commit installer**

```bash
git add Sources/Update/UpdateInstaller.swift Sources/Update/UpdateController.swift Tests/UpdateTests/UpdateInstallerTests.swift
git commit -m "feat(update): install verified updates on demand"
```

---

### Task 8: AppModel Integration and Heartbeat Startup

**Files:**
- Modify: `Sources/App/AppModel.swift`
- Modify: `Tests/AppTests/AppModelTests.swift`

- [ ] **Step 1: Write failing AppModel integration test**

Add this test to `Tests/AppTests/AppModelTests.swift`:

```swift
@MainActor
func testInitialState_canDisableBackgroundHeartbeatForTests() {
    let model = makeIsolatedModel(startsBackgroundServices: false)

    XCTAssertNil(model.heartbeat.latestServerTime)
    XCTAssertEqual(model.heartbeat.latestIntervalSeconds, 3600)
}
```

Update the helper signature in the same file:

```swift
@MainActor
private func makeIsolatedModel(startsBackgroundServices: Bool = false) -> AppModel {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("nusto-appmodel-\(UUID())")
    try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    return AppModel(
        persistence: WorkspacePersistence(directory: tempDir),
        settingsStore: SettingsStore(directory: tempDir),
        startsBackgroundServices: startsBackgroundServices
    )
}
```

- [ ] **Step 2: Run failing AppModel tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/AppModelTests
```

Expected: FAIL at compile time because `AppModel` does not have `heartbeat` or `startsBackgroundServices`.

- [ ] **Step 3: Integrate controllers into AppModel**

Modify stored properties in `Sources/App/AppModel.swift`:

```swift
    let quotaPoller = QuotaPoller()
    let memoryStore = MemoryStore()
    let paletteHost = PaletteHostController()
    let remote = RemoteController()
    let update: UpdateController
    let heartbeat: HeartbeatController
    let paneAIPoller = PaneAIPoller()
```

Modify the initializer signature:

```swift
init(
    persistence: WorkspacePersistence = WorkspacePersistence(),
    settingsStore: SettingsStore = SettingsStore(),
    startsBackgroundServices: Bool = true
) {
```

At the beginning of the initializer, before loading persisted settings, create update and heartbeat:

```swift
        let updateController = UpdateController()
        self.update = updateController
        self.heartbeat = HeartbeatController(updateSink: updateController)
```

After `remote.apply(settings: self.settings.remote)`, start or apply heartbeat:

```swift
        heartbeat.apply(settings: self.settings.remote)
        if startsBackgroundServices {
            heartbeat.start(settings: self.settings.remote)
        }
```

Inside the `$settings` sink, keep heartbeat in sync:

```swift
        $settings
            .sink { [weak self] new in
                self?.applyAtlasScope(from: new.atlas)
                self?.remote.apply(settings: new.remote)
                self?.heartbeat.apply(settings: new.remote)
            }
            .store(in: &cancellables)
```

Forward update and heartbeat UI changes:

```swift
        update.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        heartbeat.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
```

- [ ] **Step 4: Run AppModel and heartbeat tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/AppModelTests \
       -only-testing:nustoTests/HeartbeatControllerTests
```

Expected: PASS.

- [ ] **Step 5: Commit AppModel integration**

```bash
git add Sources/App/AppModel.swift Tests/AppTests/AppModelTests.swift
git commit -m "feat(heartbeat): start heartbeat from app model"
```

---

### Task 9: Titlebar Update Button and Presentation

**Files:**
- Create: `Tests/UpdateTests/UpdateStatusPresentationTests.swift`
- Create: `Sources/Update/UI/UpdateStatusButton.swift`
- Modify: `Sources/Window/MainWindowController.swift`

- [ ] **Step 1: Write failing presentation tests**

Create `Tests/UpdateTests/UpdateStatusPresentationTests.swift`:

```swift
import XCTest
@testable import Nusto

final class UpdateStatusPresentationTests: XCTestCase {
    func testShowsTitlebarButtonOnlyWhenReady() {
        XCTAssertFalse(UpdateStatusPresentation.showsTitlebarButton(for: .idle))
        XCTAssertFalse(UpdateStatusPresentation.showsTitlebarButton(for: .downloading(version: "0.2.0")))
        XCTAssertFalse(UpdateStatusPresentation.showsTitlebarButton(for: .failed(.sha256Mismatch)))
        XCTAssertTrue(UpdateStatusPresentation.showsTitlebarButton(for: .readyToInstall(.fixture(mandatory: false))))
    }

    func testAttentionWhenMandatoryOrBelowMinimum() {
        XCTAssertTrue(UpdateStatusPresentation.needsAttention(.fixture(mandatory: true)))
        XCTAssertTrue(UpdateStatusPresentation.needsAttention(.fixture(mandatory: false, minSupportedVersion: "0.2.0")))
        XCTAssertFalse(UpdateStatusPresentation.needsAttention(.fixture(mandatory: false, minSupportedVersion: "0.1.0")))
    }
}

private extension UpdateReady {
    static func fixture(mandatory: Bool, minSupportedVersion: String? = "0.1.0") -> UpdateReady {
        UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: "Release notes",
            mandatory: mandatory,
            minSupportedVersion: minSupportedVersion,
            stagedAppURL: URL(fileURLWithPath: "/tmp/Nusto.app"),
            publishedAt: "2026-05-05T09:00:00.000Z"
        )
    }
}
```

- [ ] **Step 2: Run failing presentation tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/UpdateStatusPresentationTests
```

Expected: FAIL at compile time because `UpdateStatusPresentation` does not exist.

- [ ] **Step 3: Implement Update titlebar UI**

Create `Sources/Update/UI/UpdateStatusButton.swift`:

```swift
import SwiftUI

enum UpdateStatusPresentation {
    static func showsTitlebarButton(for state: UpdateState) -> Bool {
        if case .readyToInstall = state {
            return true
        }
        return false
    }

    static func needsAttention(_ ready: UpdateReady) -> Bool {
        if ready.mandatory {
            return true
        }
        guard let min = ready.minSupportedVersion else {
            return false
        }
        return UpdateSemanticVersion(min) > UpdateSemanticVersion(ready.currentVersion)
    }
}

struct UpdateStatusButton: View {
    @ObservedObject var controller: UpdateController
    @State private var showingPopover = false

    var body: some View {
        if case .readyToInstall(let ready) = controller.state {
            Button {
                showingPopover.toggle()
            } label: {
                ZStack {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(UpdateStatusPresentation.needsAttention(ready) ? Palette.warning : Palette.cyan)
                        .frame(width: 24, height: 24)
                    if UpdateStatusPresentation.needsAttention(ready) {
                        Circle()
                            .fill(Palette.warning)
                            .overlay(Circle().stroke(Palette.background.opacity(0.95), lineWidth: 1))
                            .frame(width: 6, height: 6)
                            .frame(width: 24, height: 24, alignment: .topTrailing)
                            .offset(x: -1, y: 1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Install Nusto \(ready.targetVersion)")
            .accessibilityLabel("Install Nusto \(ready.targetVersion)")
            .popover(isPresented: $showingPopover, arrowEdge: .top) {
                UpdateInstallPopover(controller: controller, ready: ready)
            }
        }
    }
}

private struct UpdateInstallPopover: View {
    @ObservedObject var controller: UpdateController
    let ready: UpdateReady

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(UpdateStatusPresentation.needsAttention(ready) ? "Required update" : "Update ready")
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
            Text("Nusto \(ready.currentVersion) -> \(ready.targetVersion)")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
            if let notes = ready.notes, !notes.isEmpty {
                Text(notes)
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
                    .lineLimit(6)
            }
            HStack {
                Button("Not Now") {}
                    .buttonStyle(.borderless)
                Spacer()
                Button("Install and Relaunch") {
                    controller.installReadyUpdate()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 300)
        .background(Palette.background)
    }
}
```

- [ ] **Step 4: Add update button to titlebar accessory**

Modify `MainWindowController.titlebarAccessoryWidth(for:)` to accept update state:

```swift
private func updateTitlebarAccessory(for settings: SettingsModel) {
    let width = Self.titlebarAccessoryWidth(for: settings, updateState: appModel.update.state)
    titlebarHost?.rootView = TitlebarAccessoryView(appModel: appModel, width: width)
    titlebarHost?.frame = NSRect(x: 0, y: 0, width: width, height: 28)
    titlebarAccessory?.view.frame = NSRect(x: 0, y: 0, width: width, height: 28)
    titlebarAccessory?.view.isHidden = width == 0
}

private static func titlebarAccessoryWidth(for settings: SettingsModel, updateState: UpdateState) -> CGFloat {
    let showsRemote = RemoteStatusPresentation.showsTitlebarButton(remoteEnabled: settings.remote.enabled)
    let showsUpdate = UpdateStatusPresentation.showsTitlebarButton(for: updateState)
    let inset = titlebarAccessoryTrailingInset
    let quotaWidth: CGFloat = settings.quota.showInTitlebar ? 212 : 0
    let remoteWidth: CGFloat = showsRemote ? 30 : 0
    let updateWidth: CGFloat = showsUpdate ? 30 : 0
    let spacingCount = [settings.quota.showInTitlebar, showsRemote, showsUpdate].filter { $0 }.count
    let spacing = CGFloat(max(0, spacingCount - 1)) * 6
    let total = quotaWidth + remoteWidth + updateWidth + spacing
    return total == 0 ? 0 : total + inset
}
```

In `TitlebarAccessoryView.body`, add the update button after Remote:

```swift
if UpdateStatusPresentation.showsTitlebarButton(for: appModel.update.state) {
    UpdateStatusButton(controller: appModel.update)
}
```

Subscribe to `appModel.update.objectWillChange` in `addQuotaBarAccessory()`:

```swift
titlebarSettingsCancellable = appModel.objectWillChange
    .sink { [weak self] _ in
        guard let self else { return }
        self.updateTitlebarAccessory(for: self.appModel.settings)
    }
```

- [ ] **Step 5: Run titlebar presentation tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/UpdateStatusPresentationTests
```

Expected: PASS.

- [ ] **Step 6: Commit titlebar update UI**

```bash
git add Sources/Update/UI/UpdateStatusButton.swift Sources/Window/MainWindowController.swift Tests/UpdateTests/UpdateStatusPresentationTests.swift
git commit -m "feat(update): show ready updates in titlebar"
```

---

### Task 10: About Diagnostics

**Files:**
- Modify: `Sources/Settings/UI/AboutPane.swift`

- [ ] **Step 1: Add heartbeat and update diagnostics to About**

Modify `Sources/Settings/UI/AboutPane.swift` so `AboutPane` reads `AppModel` and adds diagnostic rows below Version:

```swift
struct AboutPane: View {
    @EnvironmentObject var appModel: AppModel

    var body: some View {
        SettingsPaneShell(title: "About") {
            SettingsRowCard(label: "Version") {
                let info = Bundle.main.infoDictionary
                let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
                let build = info?["CFBundleVersion"] as? String ?? "?"
                Text("Nusto v\(version)  ·  build \(build)")
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
            }
            SettingsRowCard(label: "Heartbeat") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(appModel.heartbeat.latestServerTime.map { "Last server time: \($0)" } ?? "Waiting for first heartbeat")
                        .font(Typography.body)
                        .foregroundColor(Palette.foreground)
                    if let error = appModel.heartbeat.latestError {
                        Text(error)
                            .font(Typography.tag)
                            .foregroundColor(Palette.warning)
                    }
                }
            }
            SettingsRowCard(label: "Update") {
                UpdateDiagnosticsText(state: appModel.update.state)
            }
            SettingsRowCard(label: "License") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("AGPL-3.0-or-later. Source code is the executable.")
                        .font(Typography.body)
                        .foregroundColor(Palette.foreground)
                    Text("Embeds GhosttyKit (MIT, see ghostty/LICENSE in the source tree).")
                        .font(Typography.tag)
                        .foregroundColor(Palette.subtleText)
                }
            }
        }
    }
}

private struct UpdateDiagnosticsText: View {
    let state: UpdateState

    var body: some View {
        Text(message)
            .font(Typography.body)
            .foregroundColor(color)
    }

    private var message: String {
        switch state {
        case .idle:
            "No verified update is ready."
        case .downloading(let version):
            "Downloading Nusto \(version)."
        case .verifying(let version):
            "Verifying Nusto \(version)."
        case .readyToInstall(let ready):
            "Nusto \(ready.targetVersion) is ready to install."
        case .installing(let version):
            "Installing Nusto \(version)."
        case .failed(let failure):
            failure.localizedDescription
        }
    }

    private var color: Color {
        switch state {
        case .failed:
            Palette.warning
        default:
            Palette.foreground
        }
    }
}
```

- [ ] **Step 2: Build About diagnostics**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  build
```

Expected: PASS.

- [ ] **Step 3: Commit diagnostics**

```bash
git add Sources/Settings/UI/AboutPane.swift
git commit -m "feat(update): show heartbeat update diagnostics"
```

---

### Task 11: End-to-End Verification and Hygiene

**Files:**
- Verify: all files touched by Tasks 1-10

- [ ] **Step 1: Regenerate the project from `project.yml`**

Run:

```bash
xcodegen generate
```

Expected: command exits 0 and `nusto.xcodeproj/project.pbxproj` reflects the new source and test folders.

- [ ] **Step 2: Run focused test suites**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/ServerConfigurationTests \
       -only-testing:nustoTests/InstallationIdentityStoreTests \
       -only-testing:nustoTests/HeartbeatClientTests \
       -only-testing:nustoTests/HeartbeatControllerTests \
       -only-testing:nustoTests/UpdateSemanticVersionTests \
       -only-testing:nustoTests/UpdateControllerTests \
       -only-testing:nustoTests/UpdateDownloadAndVerificationTests \
       -only-testing:nustoTests/UpdateInstallerTests \
       -only-testing:nustoTests/UpdateStatusPresentationTests \
       -only-testing:nustoTests/AppModelTests \
       -only-testing:nustoTests/SettingsModelTests
```

Expected: PASS.

- [ ] **Step 3: Run full test suite**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' test
```

Expected: PASS.

- [ ] **Step 4: Verify Release build URL guard fails without injection**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Release -destination 'platform=macOS' build
```

Expected: FAIL with `NUSTO_SERVER_BASE_URL must be set for Release builds`.

- [ ] **Step 5: Verify Release build URL guard passes with injection**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Release -destination 'platform=macOS' \
  NUSTO_SERVER_BASE_URL=https://api.example.test build
```

Expected: PASS.

- [ ] **Step 6: Inspect final git status**

Run:

```bash
git status --short --branch
```

Expected: only intended feature files are modified, and pre-existing unrelated worktree changes remain untouched.

- [ ] **Step 7: Commit final project hygiene if needed**

If `xcodegen generate` or final verification changed project metadata after the previous commits, run:

```bash
git add project.yml nusto.xcodeproj/project.pbxproj
git commit -m "chore(project): refresh heartbeat update project files"
```

If there are no unstaged feature changes, skip this commit.
