# UI Pass — Plan 6: Remote Keep-Alive

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Auto-reconnect Remote on network blips / server transients / Mac wake. Honor server-authoritative stop signals (no zombie retry storms). Add Keep-alive toggle to popover, with `revoked` / `deviceRemoved` / `rateLimited` / `versionMismatch` UI states.

**Architecture:** `RemoteController.listen()` no longer returns on error — it dispatches to `handleFailure(error:)`, which classifies via `RemoteFailureClassifier` and either schedules a reconnect with backoff+jitter (`transient`), schedules with server-given delay (`rateLimited`), or stops (`revoked` / `deviceRemoved`). Two new observers (`NetworkPathObserver`, `SystemSleepObserver`) watch network and Mac sleep state and feed the controller. WebSocket ping/pong every 30s catches dead connections fast.

**Tech Stack:** Swift 5.10 + Combine, `Network.NWPathMonitor`, `NSWorkspace` notifications, `URLSessionWebSocketTask` ping/pong, `XCTest`.

**Spec:** `docs/superpowers/specs/2026-05-11-pane-ux-and-platform-pass-design.md` (§E)

**Depends on:** Plan 1 (string catalog).

---

## Verification commands

| Purpose | Command |
| --- | --- |
| Build | `xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 \| tail -10` |
| Run unit tests | `xcodebuild ... test ...` |
| Test classifier | `xcodebuild ... -only-testing:nustoTests/RemoteFailureClassifierTests test 2>&1 \| tail -30` |

---

## Task 1: Settings field — `keepAlive: Bool = true`

**Files:**
- Modify: `Sources/Settings/SettingsModel.swift`

- [ ] **Step 1: Add `keepAlive` to `Remote` struct**

In `SettingsModel.Remote`:

```swift
var keepAlive: Bool

init(
    enabled: Bool,
    show: Bool,
    useDebugServer: Bool,
    deviceLabel: String,
    macDeviceId: String?,
    macAccessToken: String?,
    keepAlive: Bool = true
) {
    self.enabled = enabled
    self.show = show
    self.useDebugServer = useDebugServer
    self.deviceLabel = deviceLabel
    self.macDeviceId = macDeviceId
    self.macAccessToken = macAccessToken
    self.keepAlive = keepAlive
}

enum CodingKeys: String, CodingKey {
    case enabled, show, useDebugServer, deviceLabel, macDeviceId, macAccessToken, keepAlive
}

init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? false
    self.show = (try? c.decode(Bool.self, forKey: .show)) ?? false
    self.useDebugServer = (try? c.decode(Bool.self, forKey: .useDebugServer)) ?? false
    self.deviceLabel = try c.decode(String.self, forKey: .deviceLabel)
    self.macDeviceId = try c.decodeIfPresent(String.self, forKey: .macDeviceId)
    self.macAccessToken = try c.decodeIfPresent(String.self, forKey: .macAccessToken)
    self.keepAlive = (try? c.decode(Bool.self, forKey: .keepAlive)) ?? true
}
```

Update `Remote.defaults`:

```swift
static var defaults: Remote {
    Remote(
        enabled: false,
        show: false,
        useDebugServer: false,
        deviceLabel: Host.current().localizedName ?? "nusto Mac",
        macDeviceId: nil,
        macAccessToken: nil,
        keepAlive: true
    )
}
```

- [ ] **Step 2: Test legacy decode**

`Tests/Settings/SettingsModelTests.swift`:

```swift
func test_decode_legacyRemote_withoutKeepAlive_defaultsToTrue() throws {
    let legacy = """
    { "remote": {
        "enabled": true, "show": true, "useDebugServer": false,
        "deviceLabel": "MyMac", "macDeviceId": "abc", "macAccessToken": "tok"
    } }
    """.data(using: .utf8)!
    let decoded = try JSONDecoder().decode(SettingsModel.self, from: legacy)
    XCTAssertTrue(decoded.remote.keepAlive)
}
```

- [ ] **Step 3: Run test, build, commit**

```bash
xcodebuild ... -only-testing:nustoTests/SettingsModelTests test 2>&1 | tail -10
git add Sources/Settings/SettingsModel.swift Tests/Settings/SettingsModelTests.swift
git commit -m "$(cat <<'EOF'
remote: add SettingsModel.Remote.keepAlive (default true)

Custom decoder defaults to true for old settings.json files. UI for
toggling lands in popover (Task 8) and Settings → Remote (Task 9).

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 2: New connection states + classifier

**Files:**
- Modify: `Sources/Remote/RemoteModels.swift`
- Create: `Sources/Remote/RemoteFailureClassifier.swift`
- Create: `Tests/Remote/RemoteFailureClassifierTests.swift`

- [ ] **Step 1: Extend `RemoteConnectionState`**

In `RemoteModels.swift`:

```swift
enum RemoteConnectionState: Equatable {
    case unregistered
    case disabled
    case connecting
    case connected
    case disconnecting
    case error(String)

    case reconnecting(attempt: Int, nextRetryAt: Date)
    case revoked
    case deviceRemoved
    case rateLimited(until: Date)
    case versionMismatch
}
```

- [ ] **Step 2: Create `RemoteFailureClassifier.swift`**

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later.

import Foundation

enum RemoteFailureKind: Equatable {
    case networkDown
    case transient
    case rateLimited(after: TimeInterval)
    case revoked
    case deviceRemoved
    case versionMismatch
    case unknown
}

enum RemoteFailureClassifier {
    static func classify(httpStatus: Int, retryAfter: String?) -> RemoteFailureKind {
        switch httpStatus {
        case 401, 403:    return .revoked
        case 404, 410:    return .deviceRemoved
        case 429:
            if let s = retryAfter, let secs = TimeInterval(s) {
                return .rateLimited(after: secs)
            }
            return .rateLimited(after: 60)
        case 500...599:   return .transient
        default:          return .unknown
        }
    }

    static func classify(wsCloseCode: Int, reason: String?) -> RemoteFailureKind {
        switch wsCloseCode {
        case 1000, 1001:  return .transient
        case 1008:        return .revoked
        case 4001:        return .revoked
        case 4002:        return .deviceRemoved
        case 4003:        return .versionMismatch
        case 4101:
            if let r = reason, let s = TimeInterval(r) { return .rateLimited(after: s) }
            return .rateLimited(after: 60)
        case 4102:
            return .rateLimited(after: 300)
        default:          return .transient
        }
    }

    static func classify(appErrorCode: String, retryAfter: TimeInterval?) -> RemoteFailureKind {
        switch appErrorCode {
        case "unauthorized":     return .revoked
        case "forbidden":        return .revoked
        case "device_removed":   return .deviceRemoved
        case "version_too_old":  return .versionMismatch
        case "rate_limit":       return .rateLimited(after: retryAfter ?? 60)
        default:                 return .unknown
        }
    }
}
```

- [ ] **Step 3: Write tests covering every row of the matrix**

`Tests/Remote/RemoteFailureClassifierTests.swift`:

```swift
import XCTest
@testable import nusto

final class RemoteFailureClassifierTests: XCTestCase {
    func test_http_401_isRevoked() {
        XCTAssertEqual(RemoteFailureClassifier.classify(httpStatus: 401, retryAfter: nil), .revoked)
    }
    func test_http_403_isRevoked() {
        XCTAssertEqual(RemoteFailureClassifier.classify(httpStatus: 403, retryAfter: nil), .revoked)
    }
    func test_http_404_isDeviceRemoved() {
        XCTAssertEqual(RemoteFailureClassifier.classify(httpStatus: 404, retryAfter: nil), .deviceRemoved)
    }
    func test_http_410_isDeviceRemoved() {
        XCTAssertEqual(RemoteFailureClassifier.classify(httpStatus: 410, retryAfter: nil), .deviceRemoved)
    }
    func test_http_429_withHeader_isRateLimitedWithSeconds() {
        XCTAssertEqual(RemoteFailureClassifier.classify(httpStatus: 429, retryAfter: "120"), .rateLimited(after: 120))
    }
    func test_http_429_withoutHeader_defaults60() {
        XCTAssertEqual(RemoteFailureClassifier.classify(httpStatus: 429, retryAfter: nil), .rateLimited(after: 60))
    }
    func test_http_503_isTransient() {
        XCTAssertEqual(RemoteFailureClassifier.classify(httpStatus: 503, retryAfter: nil), .transient)
    }
    func test_ws_1000_isTransient() {
        XCTAssertEqual(RemoteFailureClassifier.classify(wsCloseCode: 1000, reason: nil), .transient)
    }
    func test_ws_1008_isRevoked() {
        XCTAssertEqual(RemoteFailureClassifier.classify(wsCloseCode: 1008, reason: nil), .revoked)
    }
    func test_ws_4001_isRevoked() {
        XCTAssertEqual(RemoteFailureClassifier.classify(wsCloseCode: 4001, reason: nil), .revoked)
    }
    func test_ws_4002_isDeviceRemoved() {
        XCTAssertEqual(RemoteFailureClassifier.classify(wsCloseCode: 4002, reason: nil), .deviceRemoved)
    }
    func test_ws_4003_isVersionMismatch() {
        XCTAssertEqual(RemoteFailureClassifier.classify(wsCloseCode: 4003, reason: nil), .versionMismatch)
    }
    func test_ws_4101_withReason_usesReasonSeconds() {
        XCTAssertEqual(RemoteFailureClassifier.classify(wsCloseCode: 4101, reason: "30"), .rateLimited(after: 30))
    }
    func test_ws_4102_uses5min() {
        XCTAssertEqual(RemoteFailureClassifier.classify(wsCloseCode: 4102, reason: nil), .rateLimited(after: 300))
    }
    func test_app_unauthorized_isRevoked() {
        XCTAssertEqual(RemoteFailureClassifier.classify(appErrorCode: "unauthorized", retryAfter: nil), .revoked)
    }
    func test_app_forbidden_isRevoked() {
        XCTAssertEqual(RemoteFailureClassifier.classify(appErrorCode: "forbidden", retryAfter: nil), .revoked)
    }
    func test_app_device_removed_isDeviceRemoved() {
        XCTAssertEqual(RemoteFailureClassifier.classify(appErrorCode: "device_removed", retryAfter: nil), .deviceRemoved)
    }
    func test_app_version_too_old_isVersionMismatch() {
        XCTAssertEqual(RemoteFailureClassifier.classify(appErrorCode: "version_too_old", retryAfter: nil), .versionMismatch)
    }
    func test_app_rate_limit_withRetryAfter_usesIt() {
        XCTAssertEqual(RemoteFailureClassifier.classify(appErrorCode: "rate_limit", retryAfter: 90), .rateLimited(after: 90))
    }
}
```

- [ ] **Step 4: Run, expect pass, commit**

```bash
cd /Users/quying/work/gitlab/nusto && xcodegen generate
xcodebuild ... -only-testing:nustoTests/RemoteFailureClassifierTests test 2>&1 | tail -30
git add Sources/Remote/RemoteFailureClassifier.swift Sources/Remote/RemoteModels.swift Tests/Remote/RemoteFailureClassifierTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
remote: classify failures as transient / revoked / rateLimited / etc.

Pure-function classifier for HTTP status, WS close codes, and app-level
error events. Decides whether the controller should retry, honor a
server-given delay, or stop. 18 cases covered by unit tests.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 3: NetworkPathObserver

**Files:**
- Create: `Sources/Remote/NetworkPathObserver.swift`

- [ ] **Step 1: Wrap NWPathMonitor**

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later.

import Foundation
import Network
import Combine

@MainActor
final class NetworkPathObserver: ObservableObject {
    @Published private(set) var isOnline: Bool = true

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "nusto.network-path")

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                self?.isOnline = path.status == .satisfied
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}
```

- [ ] **Step 2: Build, commit**

```bash
cd /Users/quying/work/gitlab/nusto && xcodegen generate
xcodebuild ... build 2>&1 | tail -8
git add Sources/Remote/NetworkPathObserver.swift nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
remote: NetworkPathObserver wraps NWPathMonitor

Publishes isOnline as @Published bool. RemoteController will observe
to pause retries when offline and resume immediately when online.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 4: SystemSleepObserver

**Files:**
- Create: `Sources/Remote/SystemSleepObserver.swift`

- [ ] **Step 1: Wrap NSWorkspace sleep notifications**

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later.

import AppKit
import Combine

@MainActor
final class SystemSleepObserver: ObservableObject {
    @Published private(set) var isAsleep: Bool = false

    private var willSleepObserver: NSObjectProtocol?
    private var didWakeObserver: NSObjectProtocol?

    init() {
        let nc = NSWorkspace.shared.notificationCenter
        willSleepObserver = nc.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.isAsleep = true
        }
        didWakeObserver = nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            // 1s buffer to let NWPathMonitor settle before consumers act.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.isAsleep = false
            }
        }
    }

    deinit {
        if let willSleepObserver = willSleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(willSleepObserver)
        }
        if let didWakeObserver = didWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(didWakeObserver)
        }
    }
}
```

- [ ] **Step 2: Build, commit**

```bash
git add Sources/Remote/SystemSleepObserver.swift nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
remote: SystemSleepObserver for NSWorkspace sleep/wake

Publishes isAsleep with a 1s buffer after wake to let NWPathMonitor
settle before RemoteController retries.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 5: Reconnect logic in RemoteController

**Files:**
- Modify: `Sources/Remote/RemoteController.swift`

This is the meat. Replace `listen`'s "return on error" with `handleFailure`. Add `scheduleReconnect`, `cancelReconnect`, and observers for network/sleep state.

- [ ] **Step 1: Add new state machinery**

In `RemoteController`:

```swift
private let pathObserver = NetworkPathObserver()
private let sleepObserver = SystemSleepObserver()
private var reconnectTask: Task<Void, Never>?
private var retryAttempt = 0
private var observersWired = false

private func wireObservers() {
    guard !observersWired else { return }
    observersWired = true

    // Network change
    pathObserver.$isOnline
        .removeDuplicates()
        .receive(on: DispatchQueue.main)
        .sink { [weak self] online in
            self?.networkAvailabilityChanged(online: online)
        }
        .store(in: &cancellables)

    // Sleep change
    sleepObserver.$isAsleep
        .removeDuplicates()
        .receive(on: DispatchQueue.main)
        .sink { [weak self] asleep in
            self?.sleepStateChanged(asleep: asleep)
        }
        .store(in: &cancellables)
}

private var cancellables: Set<AnyCancellable> = []

private func networkAvailabilityChanged(online: Bool) {
    guard settings.enabled, settings.keepAlive else { return }
    if online {
        // Resume immediately; reset attempt
        retryAttempt = 0
        cancelReconnect()
        startConnection()
    } else {
        cancelReconnect()
        stopConnection(state: .reconnecting(attempt: retryAttempt, nextRetryAt: .distantFuture))
    }
}

private func sleepStateChanged(asleep: Bool) {
    guard settings.enabled, settings.keepAlive else { return }
    if asleep {
        cancelReconnect()
        stopConnection(state: .reconnecting(attempt: 0, nextRetryAt: .distantFuture))
    } else {
        retryAttempt = 0
        cancelReconnect()
        startConnection()
    }
}

func cancelReconnect() {
    reconnectTask?.cancel()
    reconnectTask = nil
}
```

Call `wireObservers()` from `init` (or first `apply(settings:)`).

- [ ] **Step 2: Replace listen's return-on-error with handleFailure**

```swift
private func listen(_ socket: any RemoteWebSocket) async {
    while !Task.isCancelled {
        do {
            let event = try await socket.receive()
            handle(event)
        } catch is CancellationError {
            return
        } catch {
            handleFailure(error)
            return
        }
    }
}

private func handleFailure(_ error: Error) {
    let kind = classify(error: error)
    apply(failureKind: kind)
}

private func classify(error: Error) -> RemoteFailureKind {
    // Network-level — typically NSURLError* domain. Treat as transient
    // unless it's clearly offline (NWPathMonitor will likely also fire).
    if let urlErr = error as? URLError {
        switch urlErr.code {
        case .notConnectedToInternet, .networkConnectionLost:
            return .networkDown
        case .userAuthenticationRequired:
            return .revoked
        default:
            return .transient
        }
    }
    // RemoteWebSocket close-frame errors should expose code via a typed
    // error (see Task 7's ping/pong work) — for now classify as transient.
    return .unknown
}

private func apply(failureKind kind: RemoteFailureKind) {
    guard settings.keepAlive else {
        stopConnection(state: .error(humanReadable(kind)))
        return
    }
    switch kind {
    case .networkDown:
        stopConnection(state: .reconnecting(attempt: retryAttempt, nextRetryAt: .distantFuture))
    case .transient, .unknown:
        retryAttempt += 1
        scheduleReconnect(after: backoffDelay(attempt: retryAttempt))
    case .rateLimited(let after):
        retryAttempt = 0
        scheduleReconnect(after: after)
        snapshot.connectionState = .rateLimited(until: Date().addingTimeInterval(after))
    case .revoked:
        cancelReconnect()
        snapshot.connectionState = .revoked
    case .deviceRemoved:
        cancelReconnect()
        snapshot.connectionState = .deviceRemoved
        // Clear creds
        var next = settings
        next.macDeviceId = nil
        next.macAccessToken = nil
        onSettingsChange?(next)
    case .versionMismatch:
        cancelReconnect()
        snapshot.connectionState = .versionMismatch
    }
}

private func backoffDelay(attempt: Int) -> TimeInterval {
    let base: TimeInterval
    switch attempt {
    case 1: base = 1
    case 2: base = 2
    case 3: base = 5
    case 4: base = 15
    default: base = 30
    }
    let jitter = Double.random(in: -0.33...0.33) * base
    return max(0.5, base + jitter)
}

private func scheduleReconnect(after delay: TimeInterval) {
    cancelReconnect()
    let target = Date().addingTimeInterval(delay)
    snapshot.connectionState = .reconnecting(attempt: retryAttempt, nextRetryAt: target)
    reconnectTask = Task { [weak self] in
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        guard let self = self, !Task.isCancelled else { return }
        await MainActor.run { self.startConnection() }
    }
}

private func humanReadable(_ kind: RemoteFailureKind) -> String {
    // Catalog-localized in production; placeholder English here.
    switch kind {
    case .revoked: return "Permission revoked"
    case .deviceRemoved: return "Device removed"
    case .versionMismatch: return "Version mismatch"
    case .rateLimited: return "Rate limited"
    case .networkDown: return "Network unavailable"
    case .transient, .unknown: return "Connection error"
    }
}
```

- [ ] **Step 3: Update `setEnabled` and `forget` to cancel reconnect**

In `forget()` and `setEnabled(false)`, add:

```swift
cancelReconnect()
retryAttempt = 0
```

before the existing logic.

- [ ] **Step 4: Build, commit**

```bash
git add Sources/Remote/RemoteController.swift
git commit -m "$(cat <<'EOF'
remote: keep-alive reconnect logic with classification

Replaces listen()'s return-on-error with handleFailure that classifies
the error and either schedules a backoff retry, honors a server-given
rate-limit delay, or stops (revoked / deviceRemoved / versionMismatch).
NetworkPathObserver and SystemSleepObserver feed in to skip backoff
on network recovery / Mac wake.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 6: WebSocket ping/pong

**Files:**
- Modify: `Sources/Remote/RemoteProtocol.swift` (or wherever `RemoteWebSocket` lives)
- Modify: `Sources/Remote/RemoteController.swift`

- [ ] **Step 1: Find RemoteWebSocket and its concrete impl**

```bash
grep -n "RemoteWebSocket\|URLSessionWebSocketTask" Sources/Remote/*.swift | head -10
```

- [ ] **Step 2: Add `sendPing()` to the protocol and concrete impl**

```swift
protocol RemoteWebSocket {
    func send(_ event: ...) async throws
    func receive() async throws -> RemoteRawWebSocketEvent
    func close()
    func sendPing() async throws  // NEW
}
```

For the concrete impl wrapping `URLSessionWebSocketTask`:

```swift
func sendPing() async throws {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
        task.sendPing { error in
            if let error = error { cont.resume(throwing: error) }
            else { cont.resume() }
        }
    }
}
```

- [ ] **Step 3: Schedule ping in RemoteController**

```swift
private var pingTask: Task<Void, Never>?

private func startPingLoop(_ socket: any RemoteWebSocket) {
    pingTask?.cancel()
    pingTask = Task { [weak self] in
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if Task.isCancelled { return }
            do {
                try await withTimeout(seconds: 5) {
                    try await socket.sendPing()
                }
            } catch {
                await MainActor.run { self?.handleFailure(error) }
                return
            }
        }
    }
}

// Also call pingTask?.cancel() in stopConnection.
```

`withTimeout` is a small helper:

```swift
func withTimeout<T>(seconds: TimeInterval, operation: @escaping () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw URLError(.timedOut)
        }
        let result = try await group.next()!
        group.cancelAll()
        return result
    }
}
```

- [ ] **Step 4: Wire `startPingLoop` into `startConnection`**

```swift
private func startConnection() {
    // ... existing setup ...
    startPingLoop(socket)
}
```

- [ ] **Step 5: Build, commit**

```bash
git add Sources/Remote/RemoteProtocol.swift Sources/Remote/RemoteController.swift Sources/Remote/Concrete*.swift
git commit -m "$(cat <<'EOF'
remote: ws ping every 30s with 5s pong timeout

URLSessionWebSocketTask.sendPing wrapped in async + withTimeout.
Failed ping triggers handleFailure → reconnect. Catches dead
connections faster than waiting for read-loop to time out.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 7: Popover UI — keep-alive toggle + reconnect / revoked / removed states

**Files:**
- Modify: `Sources/Remote/UI/RemoteStatusButton.swift`
- Modify: `Sources/Remote/UI/RemoteStatusPresentation.swift` (if exists; otherwise inline in button)

- [ ] **Step 1: Add catalog entries**

```json
"remote.popover.keepAlive.label" : { ... "Keep alive" / "保持连接" ... },
"remote.popover.keepAlive.helper" : { ... "Auto-reconnect on disconnect" / "断开时自动重连" ... },
"remote.popover.reconnecting.text" : { ... "Lost connection. Retrying…" / "连接已断开，正在重试…" ... },
"remote.popover.reconnecting.attempt" : { ... "in %ds · attempt %d" / "%d 秒后 · 第 %d 次" ... },
"remote.popover.revoked.title" : { ... "Permission revoked" / "权限已撤销" ... },
"remote.popover.revoked.body" : { ... "Cloud removed this device's access. Re-pairing required." / "云端撤销了此设备的访问权限，请重新配对。" ... },
"remote.popover.revoked.cta" : { ... "Re-pair from scratch" / "重新配对" ... },
"remote.popover.deviceRemoved.title" : { ... "Device removed" / "设备已移除" ... },
"remote.popover.deviceRemoved.body" : { ... "This Mac was removed from your cloud account. Local credentials cleared." / "此 Mac 已从云端账号移除，本地凭据已清空。" ... },
"remote.popover.deviceRemoved.cta" : { ... "Register again" / "重新注册" ... },
"remote.popover.rateLimited.text" : { ... "Slowing down per server request. Retrying in %@" / "服务端要求降速，%@ 后重试" ... },
"remote.popover.versionMismatch.body" : { ... "Your nusto version is too old for the current cloud protocol. Update to reconnect." / "nusto 版本过旧，请更新后重连。" ... },
"remote.popover.versionMismatch.cta" : { ... "Open About" / "打开关于" ... },
"remote.popover.retryNow" : { ... "Retry now" / "立即重试" ... }
```

- [ ] **Step 2: Add keepalive row in RemoteStatusPopover**

After the `header` HStack:

```swift
private var keepAliveRow: some View {
    HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(localized: "remote.popover.keepAlive.label"))
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
            Text(String(localized: "remote.popover.keepAlive.helper"))
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
        }
        Spacer()
        NustoToggle(
            isOn: Binding(
                get: { controller.snapshot.keepAlive ?? true },  // expose via snapshot
                set: { controller.setKeepAlive($0) }
            ),
            disabled: false
        )
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 9)
    .background(Color.white.opacity(0.025))
    .overlay(Rectangle().fill(Color.white.opacity(0.05)).frame(height: 0.5), alignment: .top)
    .overlay(Rectangle().fill(Color.white.opacity(0.05)).frame(height: 0.5), alignment: .bottom)
}
```

Add `setKeepAlive` to `RemoteController`:

```swift
func setKeepAlive(_ on: Bool) {
    var next = settings
    next.keepAlive = on
    onSettingsChange?(next)
    apply(settings: next)
    if !on {
        cancelReconnect()
    }
}
```

Insert the row between `header` and `body(for:)`.

- [ ] **Step 3: Add new state bodies**

In `body(for state:)` switch, add cases:

```swift
case .reconnecting(let attempt, let nextRetryAt):
    reconnectingBody(attempt: attempt, nextRetryAt: nextRetryAt)
case .revoked:
    revokedBody
case .deviceRemoved:
    deviceRemovedBody
case .rateLimited(let until):
    rateLimitedBody(until: until)
case .versionMismatch:
    versionMismatchBody
```

Implement bodies (compact — same `reasonBlock` + CTA pattern as existing `errorBody`):

```swift
private func reconnectingBody(attempt: Int, nextRetryAt: Date) -> some View {
    let secs = max(0, Int(nextRetryAt.timeIntervalSinceNow))
    return HStack(alignment: .top, spacing: 10) {
        ProgressView().controlSize(.mini)
        VStack(alignment: .leading, spacing: 4) {
            Text(String(localized: "remote.popover.reconnecting.text"))
                .font(Typography.body).foregroundColor(Palette.foreground)
            Text(String(format: String(localized: "remote.popover.reconnecting.attempt"), secs, attempt))
                .font(Typography.tag).foregroundColor(Palette.warning)
        }
        Spacer()
    }
    .padding(.horizontal, 14).padding(.vertical, 12)
    .background(Palette.warning.opacity(0.06))
    .overlay(alignment: .leading) {
        Rectangle().fill(Palette.warning).frame(width: 2)
    }
    .clipShape(RoundedRectangle(cornerRadius: 4))
    .padding(.horizontal, 14).padding(.bottom, 14)
}
```

(Similar pattern for `revokedBody`, `deviceRemovedBody`, `rateLimitedBody`, `versionMismatchBody`. The CTA buttons post relevant notifications: "Re-pair" → forget + start register flow, "Register again" → forget. Use existing `controller.forget()` for both.)

- [ ] **Step 4: Update `RemoteStatusPresentation.tint` for new cases**

```swift
case .reconnecting:    Palette.warning
case .revoked:         Palette.alertRed
case .deviceRemoved:   Palette.alertRed
case .rateLimited:     Palette.warning
case .versionMismatch: Palette.warning
```

- [ ] **Step 5: Build & manual verify (rough — full integration test deferred)**

Build. Open Settings → Remote, register a device, verify popover shows. Toggle keep-alive on/off, verify it persists. Detailed disconnect testing requires server-side cooperation (which is out of scope).

- [ ] **Step 6: Commit**

```bash
git add Sources/Remote/UI/*.swift Sources/Remote/RemoteController.swift Resources/Localizable.xcstrings
git commit -m "$(cat <<'EOF'
remote: popover UI for keep-alive + reconnect / revoked / etc.

New keepAlive row right under the header. Five new state bodies:
reconnecting (with countdown), revoked, deviceRemoved, rateLimited,
versionMismatch — each with the appropriate CTA. Tints align with
RemoteStatusPresentation conventions.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 8: Mirror keep-alive in Settings → Remote pane

**Files:**
- Modify: `Sources/Remote/UI/RemoteSettingsPane.swift`

- [ ] **Step 1: Add a card row for keep-alive**

```swift
SettingsRowCard(label: String(localized: "remote.popover.keepAlive.label")) {
    HStack {
        Text(String(localized: "remote.popover.keepAlive.helper"))
            .font(Typography.body)
            .foregroundColor(Palette.subtleText)
        Spacer()
        NustoToggle(
            isOn: Binding(
                get: { appModel.settings.remote.keepAlive },
                set: { appModel.remote.setKeepAlive($0) }
            ),
            disabled: false
        )
    }
}
```

- [ ] **Step 2: Add SettingsCatalog row for searchability**

In `SettingsRoot.swift`'s `SettingsCatalog.rows`:

```swift
.init(id: "remote.keepAlive",
      label: "Keep alive",
      keywords: ["reconnect", "auto", "保活", "重连"],
      pane: .remote),
```

- [ ] **Step 3: Commit**

```bash
git add Sources/Remote/UI/RemoteSettingsPane.swift Sources/Settings/UI/SettingsRoot.swift
git commit -m "$(cat <<'EOF'
remote: mirror keep-alive toggle in Settings → Remote

Same toggle, two surfaces. Indexable in the Settings search.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Self-review checklist for plan 6

- keepAlive setting + decoder fallback → Task 1 ✓
- Failure classifier with 18 unit tests → Task 2 ✓
- Network observer → Task 3 ✓
- Sleep observer → Task 4 ✓
- Reconnect logic in controller → Task 5 ✓
- WS ping/pong → Task 6 ✓
- Popover UI for new states → Task 7 ✓
- Settings pane mirror → Task 8 ✓

After Plan 6: Remote stays connected through network blips, server transients,
and Mac sleep. Server-authoritative stop signals are honored — no zombie retry
storms. Server-team contract is documented in spec §E.8 for backend alignment.
