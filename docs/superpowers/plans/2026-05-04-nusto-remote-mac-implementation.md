# Nusto Mac Remote Control Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the Mac-side remote control feature: registration, persistent remote connection, AI-pane session publishing, QR pairing approval, visible screen snapshots, and conservative remote input routing.

**Architecture:** Add a focused `Sources/Remote` module owned by `AppModel`. `RemoteController` coordinates settings, protocol client, pane registry, snapshotter, and input router; UI surfaces observe controller state but do not own protocol behavior. Terminal-specific hooks stay in `TerminalSurface` / `GhosttyTerminalView`, and ordinary shell panes are filtered before the cloud sees them.

**Tech Stack:** Swift 5.10, SwiftUI, AppKit, URLSession, URLSessionWebSocketTask, CoreImage QR generation, GhosttyKit C API, XCTest, xcodegen/xcodebuild.

---

## Source Spec

Spec: `docs/superpowers/specs/2026-05-04-nusto-remote-mac-design.md`

This is one vertical feature slice. It should not be split further because registration, websocket connection, AI session publishing, and phone input routing must work together to produce a testable remote control loop.

## File Structure

Create:

- `Sources/Remote/RemoteModels.swift`  
  Shared domain models: connection state, input, sessions, pairing request, controller snapshot.
- `Sources/Remote/RemoteProtocol.swift`  
  Codable DTOs for the implemented `nusto-remote` HTTP/WebSocket protocol.
- `Sources/Remote/RemoteCredentialStore.swift`  
  JSON-backed V1 credential boundary that reads/writes `SettingsModel.remote`.
- `Sources/Remote/RemoteClient.swift`  
  Protocol plus URLSession implementation for register, challenge, approve/reject, websocket, and realtime sends.
- `Sources/Remote/RemoteProcessTree.swift`  
  Per-pane AI process detection using foreground pid and descendant process scan.
- `Sources/Remote/RemoteSessionRegistry.swift`  
  Live pane registry and AI-session descriptor builder.
- `Sources/Remote/RemoteScreenSnapshotter.swift`  
  Snapshot diff/throttle/sequence logic.
- `Sources/Remote/RemoteInputRouter.swift`  
  Local second-pass input validation and injection.
- `Sources/Remote/RemoteController.swift`  
  App-level lifecycle state machine and protocol orchestration.
- `Sources/Remote/UI/RemoteStatusButton.swift`  
  Minimal Terminal Signal titlebar icon and popover.
- `Sources/Remote/UI/RemoteSettingsPane.swift`  
  Staged registration / connection / pairing / approval settings pane.
- `Tests/RemoteTests/RemoteProtocolTests.swift`
- `Tests/RemoteTests/RemoteSessionRegistryTests.swift`
- `Tests/RemoteTests/RemoteInputRouterTests.swift`
- `Tests/RemoteTests/RemoteScreenSnapshotterTests.swift`
- `Tests/RemoteTests/RemoteControllerTests.swift`

Modify:

- `project.yml`  
  Add `Sources/Remote`, `Sources/Remote/UI`, and `Tests/RemoteTests` to targets.
- `nusto.xcodeproj/project.pbxproj`  
  Regenerate from `project.yml` with `xcodegen generate` after adding files.
- `Sources/Settings/SettingsModel.swift`  
  Add `remote` settings section with backward-compatible decode.
- `Tests/SettingsTests/SettingsModelTests.swift`  
  Cover remote defaults and old settings decode.
- `Sources/App/AppModel.swift`  
  Own `RemoteController`, forward settings changes, and persist remote writes.
- `Sources/Window/MainWindowController.swift`  
  Add remote titlebar accessory beside quota.
- `Sources/Settings/UI/SettingsRoot.swift`  
  Add Remote pane to sidebar/search.
- `Sources/Terminal/TerminalSurface.swift`  
  Expose foreground pid, visible text read, and remote key helpers.
- `Sources/Terminal/GhosttyTerminalView.swift`  
  Expose remote-safe wrappers around `TerminalSurface`.
- `Sources/Terminal/TerminalPane.swift`  
  Register/unregister terminal views with the remote registry.
- `Sources/Pane/PaneTreeView.swift`  
  Thread terminal registration closures from `ContentView` into leaves.
- `Sources/App/ContentView.swift`  
  Pass registry hooks into `PaneTreeView` after `AppModel` owns `RemoteController`.

## Task 1: Project Wiring and Remote Settings Model

**Files:**
- Modify: `project.yml`
- Modify: `Sources/Settings/SettingsModel.swift`
- Modify: `Tests/SettingsTests/SettingsModelTests.swift`

- [ ] **Step 1: Write failing remote settings tests**

Append these tests to `Tests/SettingsTests/SettingsModelTests.swift`:

```swift
func testDefaultSettings_hasRemoteDisabledForLocalDevelopment() {
    let s = SettingsModel.defaults
    XCTAssertFalse(s.remote.enabled)
    XCTAssertEqual(s.remote.serverBaseURL, "http://localhost:3000")
    XCTAssertFalse(s.remote.deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    XCTAssertNil(s.remote.macDeviceId)
    XCTAssertNil(s.remote.macAccessToken)
}

func testSettings_decodesOlderFileWithoutRemote() throws {
    let json = """
    {
      "appearance" : {
        "backgroundBlur" : 20,
        "reduceMotion" : false,
        "sidebarInheritsBackground" : true,
        "windowOpacity" : 0.78
      },
      "atlas" : {
        "customPathExtensions" : ["md", "markdown"],
        "customPaths" : [],
        "enabledSources" : {},
        "rememberedWorkspaceCwds" : []
      }
    }
    """.data(using: .utf8)!

    let decoded = try JSONDecoder().decode(SettingsModel.self, from: json)
    XCTAssertEqual(decoded.remote, .defaults)
}

func testRemoteSettings_roundTrip() throws {
    var s = SettingsModel.defaults
    s.remote.enabled = true
    s.remote.serverBaseURL = "https://remote.example.test"
    s.remote.deviceLabel = "Quying MacBook Pro"
    s.remote.macDeviceId = "mac_123"
    s.remote.macAccessToken = "nusto_mac_secret"

    let data = try JSONEncoder().encode(s)
    let decoded = try JSONDecoder().decode(SettingsModel.self, from: data)

    XCTAssertEqual(decoded.remote.enabled, true)
    XCTAssertEqual(decoded.remote.serverBaseURL, "https://remote.example.test")
    XCTAssertEqual(decoded.remote.deviceLabel, "Quying MacBook Pro")
    XCTAssertEqual(decoded.remote.macDeviceId, "mac_123")
    XCTAssertEqual(decoded.remote.macAccessToken, "nusto_mac_secret")
}
```

- [ ] **Step 2: Run the failing settings tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/SettingsModelTests
```

Expected: FAIL with errors that `SettingsModel` has no member `remote`.

- [ ] **Step 3: Add remote model to settings**

Update `Sources/Settings/SettingsModel.swift`:

```swift
struct SettingsModel: Codable, Equatable {
    var appearance: Appearance
    var atlas: AtlasScope
    var remote: Remote

    static let defaults = SettingsModel(
        appearance: .defaults,
        atlas: .defaults,
        remote: .defaults
    )

    init(appearance: Appearance, atlas: AtlasScope = .defaults, remote: Remote = .defaults) {
        self.appearance = appearance
        self.atlas = atlas
        self.remote = remote
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.appearance = try c.decode(Appearance.self, forKey: .appearance)
        self.atlas = (try? c.decode(AtlasScope.self, forKey: .atlas)) ?? .defaults
        self.remote = (try? c.decode(Remote.self, forKey: .remote)) ?? .defaults
    }

    enum CodingKeys: String, CodingKey { case appearance, atlas, remote }

    struct Remote: Codable, Equatable {
        var enabled: Bool
        var serverBaseURL: String
        var deviceLabel: String
        var macDeviceId: String?
        var macAccessToken: String?

        static var defaults: Remote {
            Remote(
                enabled: false,
                serverBaseURL: "http://localhost:3000",
                deviceLabel: Host.current().localizedName ?? "nusto Mac",
                macDeviceId: nil,
                macAccessToken: nil
            )
        }
    }

    // Keep existing AtlasScope and Appearance definitions below.
}
```

Edit the existing `SettingsModel` declaration in place. Preserve the existing `AtlasScope` and `Appearance` bodies and add only the `remote` property, init parameter, coding key, decode fallback, and nested `Remote` struct.

- [ ] **Step 4: Add project target paths**

Modify `project.yml`:

```yaml
    sources:
      - path: Sources/App
      - path: Sources/Window
      - path: Sources/Workspace
      - path: Sources/Pane
      - path: Sources/Terminal
      - path: Sources/Settings
      - path: Sources/Settings/UI
      - path: Sources/Shortcuts
      - path: Sources/Aesthetic
      - path: Sources/Sidebar
      - path: Sources/Quota
      - path: Sources/Context
      - path: Sources/Drawer
      - path: Sources/Export
      - path: Sources/Atlas
      - path: Sources/PaletteHost
      - path: Sources/Remote
      - path: Sources/Remote/UI
      - path: Assets.xcassets
```

And in the `nustoTests` target:

```yaml
    sources:
      - path: Tests/AppTests
      - path: Tests/WorkspaceTests
      - path: Tests/PaneTests
      - path: Tests/SettingsTests
      - path: Tests/AestheticTests
      - path: Tests/SidebarTests
      - path: Tests/QuotaTests
      - path: Tests/ContextTests
      - path: Tests/DrawerTests
      - path: Tests/AtlasTests
      - path: Tests/RemoteTests
```

- [ ] **Step 5: Run settings tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/SettingsModelTests
```

Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add project.yml Sources/Settings/SettingsModel.swift Tests/SettingsTests/SettingsModelTests.swift
git commit -m "feat(remote): add remote settings model"
```

Do not push.

## Task 2: Remote Domain Models and Protocol Encoding

**Files:**
- Create: `Sources/Remote/RemoteModels.swift`
- Create: `Sources/Remote/RemoteProtocol.swift`
- Create: `Tests/RemoteTests/RemoteProtocolTests.swift`

- [ ] **Step 1: Create failing protocol tests**

Create `Tests/RemoteTests/RemoteProtocolTests.swift`:

```swift
import XCTest
@testable import nusto

final class RemoteProtocolTests: XCTestCase {
    func testRegisterRequestEncodesProtocolShape() throws {
        let body = RemoteRegisterRequest(
            inviteToken: "invite",
            deviceLabel: "Quying MacBook Pro",
            publicKey: "nusto-v1-local",
            capabilities: .macDefaults
        )

        let encoded = try JSONEncoder.remoteProtocol.encode(body)
        let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        let capabilities = object?["capabilities"] as? [String: Any]

        XCTAssertEqual(object?["invite_token"] as? String, "invite")
        XCTAssertEqual(object?["device_label"] as? String, "Quying MacBook Pro")
        XCTAssertEqual(object?["public_key"] as? String, "nusto-v1-local")
        XCTAssertEqual(capabilities?["terminal_sessions"] as? Bool, true)
        XCTAssertEqual(capabilities?["release_check"] as? Bool, true)
        XCTAssertEqual(capabilities?["input_actions"] as? [String], ["text", "enter", "escape"])
    }

    func testSessionListReplaceEncodesAIOnlyCapabilities() throws {
        let event = RemoteOutboundEvent(
            type: "session.list.replace",
            requestId: "req_list",
            payload: RemoteSessionListReplace(sessions: [
                RemoteSessionDescriptor(
                    sessionId: "pane_ABC",
                    title: "Claude",
                    kind: .claudeCode,
                    status: .waiting,
                    lastActiveAt: "2026-05-04T00:00:00.000Z",
                    capabilities: [.text, .enter, .escape]
                )
            ])
        )

        let data = try JSONEncoder.remoteProtocol.encode(event)
        let decoded = try JSONDecoder.remoteProtocol.decode(RemoteOutboundEvent<RemoteSessionListReplace>.self, from: data)

        XCTAssertEqual(decoded.type, "session.list.replace")
        XCTAssertEqual(decoded.requestId, "req_list")
        XCTAssertEqual(decoded.payload.sessions.first?.sessionId, "pane_ABC")
        XCTAssertEqual(decoded.payload.sessions.first?.capabilities, [.text, .enter, .escape])
    }

    func testPhoneInputDecodesTextAndEscape() throws {
        let textJSON = """
        {"binding_id":"bind_1","session_id":"pane_1","input":{"kind":"text","text":"continue"}}
        """.data(using: .utf8)!
        let escapeJSON = """
        {"binding_id":"bind_1","session_id":"pane_1","input":{"kind":"action","action":"escape"}}
        """.data(using: .utf8)!

        let text = try JSONDecoder.remoteProtocol.decode(RemotePhoneInputSubmit.self, from: textJSON)
        let escape = try JSONDecoder.remoteProtocol.decode(RemotePhoneInputSubmit.self, from: escapeJSON)

        XCTAssertEqual(text.input, .text("continue"))
        XCTAssertEqual(escape.input, .action(.escape))
    }
}
```

- [ ] **Step 2: Run protocol tests and verify failure**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/RemoteProtocolTests
```

Expected: FAIL because `RemoteProtocolTests` is not in the project or remote protocol types do not exist.

- [ ] **Step 3: Add remote domain models**

Create `Sources/Remote/RemoteModels.swift`:

```swift
import Foundation

enum RemoteConnectionState: Equatable {
    case unregistered
    case disabled
    case connecting
    case connected
    case disconnecting
    case error(String)
}

enum RemoteInputAction: String, Codable, Equatable, CaseIterable {
    case enter
    case escape
}

enum RemoteInputCapability: String, Codable, Equatable, CaseIterable {
    case text
    case enter
    case escape
}

enum RemoteInput: Equatable {
    case text(String)
    case action(RemoteInputAction)
}

enum RemoteSessionKind: String, Codable, Equatable {
    case claudeCode = "claude-code"
    case codex
    case shell
    case logs
    case other
}

enum RemoteSessionStatus: String, Codable, Equatable {
    case idle
    case running
    case waiting
    case error
    case closed
}

struct RemotePairingRequest: Identifiable, Equatable {
    var id: String { phoneDeviceId }
    let challengeId: String
    let phoneDeviceId: String
    let displayName: String
    let userAgent: String
    let requestedAt: Date
}

struct RemotePairingChallenge: Equatable {
    let challengeId: String
    let pairingURL: URL
    let expiresAt: Date

    var pairingCode: String {
        URLComponents(url: pairingURL, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "code" })?
            .value ?? ""
    }
}

struct RemoteControllerSnapshot: Equatable {
    var connectionState: RemoteConnectionState
    var connectedDeviceNames: [String]
    var aiSessionCount: Int
    var pairingChallenge: RemotePairingChallenge?
    var pendingPairingRequests: [RemotePairingRequest]

    static let unregistered = RemoteControllerSnapshot(
        connectionState: .unregistered,
        connectedDeviceNames: [],
        aiSessionCount: 0,
        pairingChallenge: nil,
        pendingPairingRequests: []
    )
}
```

- [ ] **Step 4: Add protocol DTOs**

Create `Sources/Remote/RemoteProtocol.swift`:

```swift
import Foundation

extension JSONEncoder {
    static var remoteProtocol: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }
}

extension JSONDecoder {
    static var remoteProtocol: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}

struct RemoteEnvelope<Data: Codable>: Codable {
    let ok: Bool
    let data: Data?
    let error: RemoteErrorEnvelope?
}

struct RemoteErrorEnvelope: Codable, Equatable {
    let code: String
    let message: String
    let requestId: String?
}

struct RemoteCapabilities: Codable, Equatable {
    let terminalSessions: Bool
    let inputActions: [RemoteInputCapability]
    let releaseCheck: Bool

    static let macDefaults = RemoteCapabilities(
        terminalSessions: true,
        inputActions: [.text, .enter, .escape],
        releaseCheck: true
    )
}

struct RemoteRegisterRequest: Codable, Equatable {
    let inviteToken: String
    let deviceLabel: String
    let publicKey: String
    let capabilities: RemoteCapabilities
}

struct RemoteRegisterResponse: Codable, Equatable {
    let macDeviceId: String
    let macAccessToken: String
    let serverTime: String
}

struct RemoteCreatePairingChallengeRequest: Codable, Equatable {
    let ttlSeconds: Int
    let labelHint: String?
}

struct RemoteCreatePairingChallengeResponse: Codable, Equatable {
    let challengeId: String
    let pairingUrl: String
    let expiresAt: String
}

struct RemoteApprovePairingRequest: Codable, Equatable {
    let phoneDeviceId: String
    let label: String
}

struct RemoteApprovePairingResponse: Codable, Equatable {
    let bindingId: String
    let status: String
}

struct RemoteRejectPairingResponse: Codable, Equatable {
    let challengeId: String
    let status: String
}

struct RemoteOutboundEvent<Payload: Codable>: Codable, Equatable where Payload: Equatable {
    let type: String
    let requestId: String?
    let payload: Payload
}

struct RemoteInboundEvent<Payload: Codable>: Codable {
    let eventId: String?
    let sentAt: String?
    let type: String
    let requestId: String?
    let payload: Payload
}

struct RemoteSessionListReplace: Codable, Equatable {
    let sessions: [RemoteSessionDescriptor]
}

struct RemoteSessionDescriptor: Codable, Equatable {
    let sessionId: String
    let title: String
    let kind: RemoteSessionKind
    let status: RemoteSessionStatus
    let lastActiveAt: String
    let capabilities: [RemoteInputCapability]
}

struct RemoteSessionOutputAppend: Codable, Equatable {
    let sessionId: String
    let seq: Int
    let stream: String
    let text: String
    let style: String
}

struct RemotePairingRequestedPayload: Codable, Equatable {
    let challengeId: String
    let phoneDeviceId: String
    let displayName: String
    let userAgent: String
    let requestedAt: String
}

struct RemotePhoneInputSubmit: Codable, Equatable {
    let bindingId: String
    let sessionId: String
    let input: RemoteInput
}

extension RemoteInput: Codable {
    private enum CodingKeys: String, CodingKey { case kind, text, action }
    private enum Kind: String, Codable { case text, action }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        switch kind {
        case .text:
            self = .text(try c.decode(String.self, forKey: .text))
        case .action:
            self = .action(try c.decode(RemoteInputAction.self, forKey: .action))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let text):
            try c.encode(Kind.text, forKey: .kind)
            try c.encode(text, forKey: .text)
        case .action(let action):
            try c.encode(Kind.action, forKey: .kind)
            try c.encode(action, forKey: .action)
        }
    }
}
```

- [ ] **Step 5: Regenerate project**

Run:

```bash
command -v xcodegen
xcodegen generate
```

Expected: the first command prints an `xcodegen` path, and `nusto.xcodeproj/project.pbxproj` changes to include `Sources/Remote` and `Tests/RemoteTests`. If the first command exits non-zero, stop the task and install XcodeGen before continuing.

- [ ] **Step 6: Run protocol tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/RemoteProtocolTests
```

Expected: PASS.

- [ ] **Step 7: Commit**

```bash
git add project.yml nusto.xcodeproj Sources/Remote/RemoteModels.swift Sources/Remote/RemoteProtocol.swift Tests/RemoteTests/RemoteProtocolTests.swift
git commit -m "feat(remote): add protocol models"
```

Do not push.

## Task 3: Terminal Surface Remote Hooks

**Files:**
- Modify: `Sources/Terminal/TerminalSurface.swift`
- Modify: `Sources/Terminal/GhosttyTerminalView.swift`

- [ ] **Step 1: Add terminal surface hooks**

In `Sources/Terminal/TerminalSurface.swift`, add these methods near the existing input and lifecycle helpers:

```swift
var foregroundPID: Int32? {
    guard let h = handle else { return nil }
    let pid = ghostty_surface_foreground_pid(h)
    guard pid > 0, pid <= UInt64(Int32.max) else { return nil }
    return Int32(pid)
}

func readVisibleText() -> String {
    guard let h = handle else { return "" }
    var selection = ghostty_selection_s(
        top_left: ghostty_point_s(
            tag: GHOSTTY_POINT_VIEWPORT,
            coord: GHOSTTY_POINT_COORD_TOP_LEFT,
            x: 0,
            y: 0
        ),
        bottom_right: ghostty_point_s(
            tag: GHOSTTY_POINT_VIEWPORT,
            coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT,
            x: UInt32.max,
            y: UInt32.max
        ),
        rectangle: true
    )
    var out = ghostty_text_s()
    guard ghostty_surface_read_text(h, selection, &out) else { return "" }
    defer { ghostty_surface_free_text(h, &out) }
    guard let cstr = out.text, out.text_len > 0 else { return "" }
    let data = Data(bytes: cstr, count: Int(out.text_len))
    return String(data: data, encoding: .utf8) ?? ""
}

func sendRemoteEnter() {
    sendVirtualKey(keyCode: UInt32(kVK_Return), text: "\r")
}

func sendRemoteEscape() {
    sendVirtualKey(keyCode: UInt32(kVK_Escape), text: "\u{1B}")
}

private func sendVirtualKey(keyCode: UInt32, text: String?) {
    _ = sendKey(action: GHOSTTY_ACTION_PRESS, mods: 0, keycode: keyCode, text: text)
    _ = sendKey(action: GHOSTTY_ACTION_RELEASE, mods: 0, keycode: keyCode, text: nil)
}
```

Add `import Carbon.HIToolbox` at the top of the file so `kVK_Return` and `kVK_Escape` are available.

- [ ] **Step 2: Add Ghostty view wrappers**

In `Sources/Terminal/GhosttyTerminalView.swift`, add:

```swift
func remoteForegroundPID() -> Int32? {
    surface?.foregroundPID
}

func remoteVisibleTextSnapshot() -> String {
    surface?.readVisibleText() ?? ""
}

func injectRemoteInput(_ input: RemoteInput) {
    switch input {
    case .text(let text):
        injectText(text)
    case .action(.enter):
        surface?.sendRemoteEnter()
    case .action(.escape):
        surface?.sendRemoteEscape()
    }
}
```

- [ ] **Step 3: Build**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' build
```

Expected: PASS. If Swift complains that `selection` is never mutated, change `var selection` to `let selection`.

- [ ] **Step 4: Commit**

```bash
git add Sources/Terminal/TerminalSurface.swift Sources/Terminal/GhosttyTerminalView.swift
git commit -m "feat(remote): expose terminal remote hooks"
```

Do not push.

## Task 4: AI Pane Detection and Session Registry

**Files:**
- Create: `Sources/Remote/RemoteProcessTree.swift`
- Create: `Sources/Remote/RemoteSessionRegistry.swift`
- Create: `Tests/RemoteTests/RemoteSessionRegistryTests.swift`

- [ ] **Step 1: Write failing registry tests**

Create `Tests/RemoteTests/RemoteSessionRegistryTests.swift`:

```swift
import XCTest
@testable import nusto

final class RemoteSessionRegistryTests: XCTestCase {
    @MainActor
    func testBuildSessions_includesOnlyAIPanes() {
        let registry = RemoteSessionRegistry(
            processSnapshot: {
                [
                    ProcInfo(pid: 10, ppid: 1, name: "zsh"),
                    ProcInfo(pid: 11, ppid: 10, name: "claude"),
                    ProcInfo(pid: 20, ppid: 1, name: "zsh")
                ]
            },
            now: { Date(timeIntervalSince1970: 1_777_831_200) }
        )
        let aiPane = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
        let shellPane = UUID(uuidString: "00000000-0000-0000-0000-000000000022")!

        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: aiPane,
            title: "Claude",
            foregroundPID: 10,
            visibleText: "claude screen"
        ))
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: shellPane,
            title: "Shell",
            foregroundPID: 20,
            visibleText: "shell screen"
        ))

        let sessions = registry.currentAISessions()

        XCTAssertEqual(sessions.map(\.sessionId), ["pane_00000000-0000-0000-0000-000000000011"])
        XCTAssertEqual(sessions.first?.kind, .claudeCode)
        XCTAssertEqual(sessions.first?.capabilities, [.text, .enter, .escape])
    }

    @MainActor
    func testHandleForSession_returnsNilWhenPaneStopsBeingAI() {
        var snapshot = [
            ProcInfo(pid: 10, ppid: 1, name: "zsh"),
            ProcInfo(pid: 11, ppid: 10, name: "claude")
        ]
        let registry = RemoteSessionRegistry(processSnapshot: { snapshot })
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000033")!
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 10,
            visibleText: ""
        )

        registry.upsertTerminal(handle)
        XCTAssertNotNil(registry.handle(forSessionId: "pane_\(paneId.uuidString.lowercased())"))

        snapshot = [ProcInfo(pid: 10, ppid: 1, name: "zsh")]
        XCTAssertNil(registry.handle(forSessionId: "pane_\(paneId.uuidString.lowercased())"))
    }
}
```

- [ ] **Step 2: Run failing registry tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/RemoteSessionRegistryTests
```

Expected: FAIL because `RemoteSessionRegistry` and `RemoteTerminalHandle` do not exist.

- [ ] **Step 3: Implement process detection**

Create `Sources/Remote/RemoteProcessTree.swift`:

```swift
import Darwin
import Foundation

enum RemoteAIProcessKind: Equatable {
    case claude
    case codex

    var sessionKind: RemoteSessionKind {
        switch self {
        case .claude: .claudeCode
        case .codex: .codex
        }
    }

    var title: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        }
    }
}

enum RemoteProcessTree {
    static func detectAI(foregroundPID: Int32?, processes: [ProcInfo]) -> RemoteAIProcessKind? {
        guard let foregroundPID else { return nil }
        var children: [Int32: [Int32]] = [:]
        var names: [Int32: String] = [:]
        for proc in processes {
            children[proc.ppid, default: []].append(proc.pid)
            names[proc.pid] = proc.name.lowercased()
        }

        var stack = [foregroundPID]
        var sawCodex = false
        while let pid = stack.popLast() {
            switch names[pid] {
            case "claude":
                return .claude
            case "codex":
                sawCodex = true
            default:
                break
            }
            stack.append(contentsOf: children[pid] ?? [])
        }
        return sawCodex ? .codex : nil
    }

    static func liveSysctlSnapshot() -> [ProcInfo] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        let count = size / stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        let read = procs.withUnsafeMutableBytes { buf -> Int32 in
            var sz = buf.count
            return sysctl(&mib, 4, buf.baseAddress, &sz, nil, 0)
        }
        guard read == 0 else { return [] }
        return procs.compactMap { p in
            let pid = p.kp_proc.p_pid
            guard pid > 0 else { return nil }
            let ppid = p.kp_eproc.e_ppid
            let name: String = withUnsafeBytes(of: p.kp_proc.p_comm) { raw in
                let bytes = raw.bindMemory(to: CChar.self)
                guard let base = bytes.baseAddress else { return "" }
                return String(cString: base)
            }
            return ProcInfo(pid: pid, ppid: ppid, name: name)
        }
    }
}
```

- [ ] **Step 4: Implement registry**

Create `Sources/Remote/RemoteSessionRegistry.swift`:

```swift
import Foundation

@MainActor
final class RemoteSessionRegistry: ObservableObject {
    private var terminals: [UUID: RemoteTerminalHandle] = [:]
    private let processSnapshot: () -> [ProcInfo]
    private let now: () -> Date

    init(
        processSnapshot: @escaping () -> [ProcInfo] = RemoteProcessTree.liveSysctlSnapshot,
        now: @escaping () -> Date = Date.init
    ) {
        self.processSnapshot = processSnapshot
        self.now = now
    }

    func upsertTerminal(_ handle: RemoteTerminalHandle) {
        terminals[handle.paneId] = handle
        objectWillChange.send()
    }

    func removeTerminal(paneId: UUID) {
        terminals.removeValue(forKey: paneId)
        objectWillChange.send()
    }

    func currentAISessions() -> [RemoteSessionDescriptor] {
        let processes = processSnapshot()
        return terminals.values
            .compactMap { handle -> RemoteSessionDescriptor? in
                guard let kind = RemoteProcessTree.detectAI(
                    foregroundPID: handle.foregroundPID(),
                    processes: processes
                ) else { return nil }
                return RemoteSessionDescriptor(
                    sessionId: Self.sessionId(for: handle.paneId),
                    title: handle.title.isEmpty ? kind.title : handle.title,
                    kind: kind.sessionKind,
                    status: .waiting,
                    lastActiveAt: Self.iso8601(now()),
                    capabilities: [.text, .enter, .escape]
                )
            }
            .sorted { $0.sessionId < $1.sessionId }
    }

    func handle(forSessionId sessionId: String) -> RemoteTerminalHandle? {
        guard let paneId = Self.paneId(fromSessionId: sessionId),
              let handle = terminals[paneId] else { return nil }
        let kind = RemoteProcessTree.detectAI(
            foregroundPID: handle.foregroundPID(),
            processes: processSnapshot()
        )
        return kind == nil ? nil : handle
    }

    static func sessionId(for paneId: UUID) -> String {
        "pane_\(paneId.uuidString.lowercased())"
    }

    static func paneId(fromSessionId sessionId: String) -> UUID? {
        guard sessionId.hasPrefix("pane_") else { return nil }
        return UUID(uuidString: String(sessionId.dropFirst(5)))
    }

    private static func iso8601(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}

struct RemoteTerminalHandle {
    let paneId: UUID
    let title: String
    let foregroundPID: () -> Int32?
    let visibleText: () -> String
    let injectInput: (RemoteInput) -> Void
}

extension RemoteTerminalHandle {
    static func live(paneId: UUID, title: String, view: GhosttyTerminalView) -> RemoteTerminalHandle {
        RemoteTerminalHandle(
            paneId: paneId,
            title: title,
            foregroundPID: { [weak view] in view?.remoteForegroundPID() },
            visibleText: { [weak view] in view?.remoteVisibleTextSnapshot() ?? "" },
            injectInput: { [weak view] input in view?.injectRemoteInput(input) }
        )
    }

    static func fake(
        paneId: UUID,
        title: String,
        foregroundPID: Int32?,
        visibleText: String,
        injected: ((RemoteInput) -> Void)? = nil
    ) -> RemoteTerminalHandle {
        RemoteTerminalHandle(
            paneId: paneId,
            title: title,
            foregroundPID: { foregroundPID },
            visibleText: { visibleText },
            injectInput: { injected?($0) }
        )
    }
}
```

- [ ] **Step 5: Run registry tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/RemoteSessionRegistryTests
```

Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add Sources/Remote/RemoteProcessTree.swift Sources/Remote/RemoteSessionRegistry.swift Tests/RemoteTests/RemoteSessionRegistryTests.swift
git commit -m "feat(remote): detect AI terminal sessions"
```

Do not push.

## Task 5: Pane Registration From Live Terminal Views

**Files:**
- Modify: `Sources/Terminal/TerminalPane.swift`
- Modify: `Sources/Pane/PaneTreeView.swift`

- [ ] **Step 1: Add registration closures to TerminalPane**

Modify `Sources/Terminal/TerminalPane.swift`:

```swift
struct TerminalPane: NSViewRepresentable {
    let pane: Pane
    let process: TerminalProcess
    var onClick: () -> Void = {}
    var onTerminalReady: (UUID, GhosttyTerminalView) -> Void = { _, _ in }
    var onTerminalRemoved: (UUID) -> Void = { _ in }

    final class Coordinator {
        var paneId: UUID
        var onTerminalRemoved: (UUID) -> Void

        init(paneId: UUID, onTerminalRemoved: @escaping (UUID) -> Void) {
            self.paneId = paneId
            self.onTerminalRemoved = onTerminalRemoved
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(paneId: pane.id, onTerminalRemoved: onTerminalRemoved)
    }

    func makeNSView(context: Context) -> GhosttyTerminalView {
        let view = GhosttyTerminalView()
        view.start(
            executable: process.executable,
            args: process.args,
            cwd: process.cwd,
            env: process.env
        )
        view.onMouseDown = { onClick() }
        onTerminalReady(pane.id, view)
        return view
    }

    func updateNSView(_ nsView: GhosttyTerminalView, context: Context) {
        nsView.onMouseDown = { onClick() }
        context.coordinator.paneId = pane.id
        context.coordinator.onTerminalRemoved = onTerminalRemoved
        onTerminalReady(pane.id, nsView)
    }

    static func dismantleNSView(_ nsView: GhosttyTerminalView, coordinator: Coordinator) {
        coordinator.onTerminalRemoved(coordinator.paneId)
    }
}
```

- [ ] **Step 2: Thread closures through PaneTreeView**

Modify `Sources/Pane/PaneTreeView.swift`:

```swift
struct PaneTreeView: View {
    let root: PaneNode
    let focusedPaneId: UUID?
    let reduceMotion: Bool
    let onPaneFocus: (UUID) -> Void
    var onTerminalReady: (Pane, GhosttyTerminalView) -> Void = { _, _ in }
    var onTerminalRemoved: (UUID) -> Void = { _ in }
```

And in the `TerminalPane` call:

```swift
TerminalPane(
    pane: pane,
    process: .defaultShell,
    onClick: { onPaneFocus(pane.id) },
    onTerminalReady: { _, view in onTerminalReady(pane, view) },
    onTerminalRemoved: onTerminalRemoved
)
```

- [ ] **Step 3: Build**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' build
```

Expected: PASS.

- [ ] **Step 4: Commit**

```bash
git add Sources/Terminal/TerminalPane.swift Sources/Pane/PaneTreeView.swift
git commit -m "feat(remote): register live terminal panes"
```

Do not push.

## Task 6: Snapshotter and Input Router

**Files:**
- Create: `Sources/Remote/RemoteScreenSnapshotter.swift`
- Create: `Sources/Remote/RemoteInputRouter.swift`
- Create: `Tests/RemoteTests/RemoteScreenSnapshotterTests.swift`
- Create: `Tests/RemoteTests/RemoteInputRouterTests.swift`

- [ ] **Step 1: Write snapshotter tests**

Create `Tests/RemoteTests/RemoteScreenSnapshotterTests.swift`:

```swift
import XCTest
@testable import nusto

final class RemoteScreenSnapshotterTests: XCTestCase {
    @MainActor
    func testSnapshotterEmitsOnlyChangedNonEmptySnapshots() {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000044")!
        var text = "first"
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: text
        )
        let snapshotter = RemoteScreenSnapshotter()

        let first = snapshotter.makeSnapshot(sessionId: "pane_\(paneId.uuidString.lowercased())", handle: handle)
        let duplicate = snapshotter.makeSnapshot(sessionId: "pane_\(paneId.uuidString.lowercased())", handle: handle)

        text = "second"
        let changedHandle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 1,
            visibleText: text
        )
        let second = snapshotter.makeSnapshot(sessionId: "pane_\(paneId.uuidString.lowercased())", handle: changedHandle)

        XCTAssertEqual(first?.seq, 1)
        XCTAssertEqual(first?.stream, "system")
        XCTAssertEqual(first?.text, "first")
        XCTAssertNil(duplicate)
        XCTAssertEqual(second?.seq, 2)
        XCTAssertEqual(second?.text, "second")
    }
}
```

- [ ] **Step 2: Write input router tests**

Create `Tests/RemoteTests/RemoteInputRouterTests.swift`:

```swift
import XCTest
@testable import nusto

final class RemoteInputRouterTests: XCTestCase {
    @MainActor
    func testRouterInjectsAllowedInputIntoAIPane() {
        var injected: [RemoteInput] = []
        let registry = RemoteSessionRegistry(
            processSnapshot: {
                [
                    ProcInfo(pid: 10, ppid: 1, name: "zsh"),
                    ProcInfo(pid: 11, ppid: 10, name: "codex")
                ]
            }
        )
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000055")!
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Codex",
            foregroundPID: 10,
            visibleText: "",
            injected: { injected.append($0) }
        ))
        let router = RemoteInputRouter(sessionRegistry: registry)

        let result = router.route(
            RemotePhoneInputSubmit(
                bindingId: "bind_1",
                sessionId: RemoteSessionRegistry.sessionId(for: paneId),
                input: .action(.enter)
            ),
            remoteEnabled: true
        )

        XCTAssertEqual(result, .executed)
        XCTAssertEqual(injected, [.action(.enter)])
    }

    @MainActor
    func testRouterRejectsDisabledRemoteAndNonAIPanes() {
        var injected: [RemoteInput] = []
        let registry = RemoteSessionRegistry(
            processSnapshot: { [ProcInfo(pid: 10, ppid: 1, name: "zsh")] }
        )
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000066")!
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Shell",
            foregroundPID: 10,
            visibleText: "",
            injected: { injected.append($0) }
        ))
        let router = RemoteInputRouter(sessionRegistry: registry)
        let payload = RemotePhoneInputSubmit(
            bindingId: "bind_1",
            sessionId: RemoteSessionRegistry.sessionId(for: paneId),
            input: .text("continue")
        )

        XCTAssertEqual(router.route(payload, remoteEnabled: false), .rejected(.remoteDisabled))
        XCTAssertEqual(router.route(payload, remoteEnabled: true), .rejected(.sessionUnavailable))
        XCTAssertTrue(injected.isEmpty)
    }
}
```

- [ ] **Step 3: Run failing tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/RemoteScreenSnapshotterTests \
  -only-testing:nustoTests/RemoteInputRouterTests
```

Expected: FAIL because snapshotter and router do not exist.

- [ ] **Step 4: Implement snapshotter**

Create `Sources/Remote/RemoteScreenSnapshotter.swift`:

```swift
import Foundation

@MainActor
final class RemoteScreenSnapshotter {
    private var lastTextBySessionId: [String: String] = [:]
    private var seqBySessionId: [String: Int] = [:]

    func makeSnapshot(sessionId: String, handle: RemoteTerminalHandle) -> RemoteSessionOutputAppend? {
        let text = handle.visibleText()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard lastTextBySessionId[sessionId] != text else { return nil }

        lastTextBySessionId[sessionId] = text
        let nextSeq = (seqBySessionId[sessionId] ?? 0) + 1
        seqBySessionId[sessionId] = nextSeq

        return RemoteSessionOutputAppend(
            sessionId: sessionId,
            seq: nextSeq,
            stream: "system",
            text: text,
            style: "plain"
        )
    }

    func prune(activeSessionIds: Set<String>) {
        lastTextBySessionId = lastTextBySessionId.filter { activeSessionIds.contains($0.key) }
        seqBySessionId = seqBySessionId.filter { activeSessionIds.contains($0.key) }
    }
}
```

- [ ] **Step 5: Implement input router**

Create `Sources/Remote/RemoteInputRouter.swift`:

```swift
import Foundation

@MainActor
final class RemoteInputRouter {
    enum Result: Equatable {
        case executed
        case rejected(Reason)
    }

    enum Reason: Equatable {
        case remoteDisabled
        case unsupportedInput
        case textTooLong
        case sessionUnavailable
    }

    private let sessionRegistry: RemoteSessionRegistry
    private let maxTextLength: Int

    init(sessionRegistry: RemoteSessionRegistry, maxTextLength: Int = 8_000) {
        self.sessionRegistry = sessionRegistry
        self.maxTextLength = maxTextLength
    }

    func route(_ input: RemotePhoneInputSubmit, remoteEnabled: Bool) -> Result {
        guard remoteEnabled else { return .rejected(.remoteDisabled) }

        switch input.input {
        case .text(let text):
            guard !text.isEmpty else { return .rejected(.unsupportedInput) }
            guard text.count <= maxTextLength else { return .rejected(.textTooLong) }
        case .action(.enter), .action(.escape):
            break
        }

        guard let handle = sessionRegistry.handle(forSessionId: input.sessionId) else {
            return .rejected(.sessionUnavailable)
        }

        handle.injectInput(input.input)
        return .executed
    }
}
```

- [ ] **Step 6: Run tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/RemoteScreenSnapshotterTests \
  -only-testing:nustoTests/RemoteInputRouterTests
```

Expected: PASS.

- [ ] **Step 7: Commit**

```bash
git add Sources/Remote/RemoteScreenSnapshotter.swift Sources/Remote/RemoteInputRouter.swift Tests/RemoteTests/RemoteScreenSnapshotterTests.swift Tests/RemoteTests/RemoteInputRouterTests.swift
git commit -m "feat(remote): add snapshot and input routing"
```

Do not push.

## Task 7: Remote Client

**Files:**
- Create: `Sources/Remote/RemoteClient.swift`
- Create: `Sources/Remote/RemoteCredentialStore.swift`

- [ ] **Step 1: Add credential store**

Create `Sources/Remote/RemoteCredentialStore.swift`:

```swift
import Foundation

struct RemoteCredentialStore {
    var settings: SettingsModel.Remote

    var isRegistered: Bool {
        settings.macDeviceId?.isEmpty == false && settings.macAccessToken?.isEmpty == false
    }

    var bearerToken: String? {
        settings.macAccessToken
    }

    mutating func applyRegistration(_ response: RemoteRegisterResponse) {
        settings.macDeviceId = response.macDeviceId
        settings.macAccessToken = response.macAccessToken
    }

    mutating func clearRegistration() {
        settings.macDeviceId = nil
        settings.macAccessToken = nil
        settings.enabled = false
    }
}
```

- [ ] **Step 2: Add client protocol and implementation**

Create `Sources/Remote/RemoteClient.swift`:

```swift
import Foundation

protocol RemoteClientProtocol {
    func register(baseURL: URL, inviteToken: String, deviceLabel: String) async throws -> RemoteRegisterResponse
    func createPairingChallenge(baseURL: URL, token: String) async throws -> RemoteCreatePairingChallengeResponse
    func approvePairing(baseURL: URL, token: String, challengeId: String, phoneDeviceId: String, label: String) async throws -> RemoteApprovePairingResponse
    func rejectPairing(baseURL: URL, token: String, challengeId: String) async throws
    func connectMacWebSocket(baseURL: URL, token: String) -> RemoteWebSocket
}

protocol RemoteWebSocket {
    func receive() async throws -> RemoteRawWebSocketEvent
    func send<P: Codable & Equatable>(_ event: RemoteOutboundEvent<P>) async throws
    func close()
}

struct RemoteRawWebSocketEvent: Equatable {
    let type: String
    let requestId: String?
    let payload: Data
}

enum RemoteClientError: LocalizedError, Equatable {
    case invalidBaseURL
    case httpStatus(Int, String)
    case remoteError(String, String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            "Remote server URL is invalid."
        case .httpStatus(let status, let body):
            "Remote server returned HTTP \(status): \(body)"
        case .remoteError(let code, let message):
            "\(code): \(message)"
        case .invalidResponse:
            "Remote server response is invalid."
        }
    }
}

final class RemoteClient: RemoteClientProtocol {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func register(baseURL: URL, inviteToken: String, deviceLabel: String) async throws -> RemoteRegisterResponse {
        let body = RemoteRegisterRequest(
            inviteToken: inviteToken,
            deviceLabel: deviceLabel,
            publicKey: "nusto-v1-local",
            capabilities: .macDefaults
        )
        return try await post(
            baseURL: baseURL,
            path: "/api/v1/mac/register",
            token: nil,
            body: body,
            response: RemoteRegisterResponse.self
        )
    }

    func createPairingChallenge(baseURL: URL, token: String) async throws -> RemoteCreatePairingChallengeResponse {
        try await post(
            baseURL: baseURL,
            path: "/api/v1/mac/pairing-challenges",
            token: token,
            body: RemoteCreatePairingChallengeRequest(ttlSeconds: 300, labelHint: "nusto"),
            response: RemoteCreatePairingChallengeResponse.self
        )
    }

    func approvePairing(baseURL: URL, token: String, challengeId: String, phoneDeviceId: String, label: String) async throws -> RemoteApprovePairingResponse {
        try await post(
            baseURL: baseURL,
            path: "/api/v1/mac/pairing-challenges/\(challengeId)/approve",
            token: token,
            body: RemoteApprovePairingRequest(phoneDeviceId: phoneDeviceId, label: label),
            response: RemoteApprovePairingResponse.self
        )
    }

    func rejectPairing(baseURL: URL, token: String, challengeId: String) async throws {
        let _: RemoteRejectPairingResponse = try await post(
            baseURL: baseURL,
            path: "/api/v1/mac/pairing-challenges/\(challengeId)/reject",
            token: token,
            body: EmptyRemoteRequest(),
            response: RemoteRejectPairingResponse.self
        )
    }

    func connectMacWebSocket(baseURL: URL, token: String) -> RemoteWebSocket {
        RemoteURLSessionWebSocket(baseURL: baseURL, token: token, session: session)
    }

    private func post<Body: Encodable, Response: Decodable>(
        baseURL: URL,
        path: String,
        token: String?,
        body: Body,
        response: Response.Type
    ) async throws -> Response {
        guard let url = URL(string: path, relativeTo: baseURL) else { throw RemoteClientError.invalidBaseURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        }
        request.httpBody = try JSONEncoder.remoteProtocol.encode(body)

        let (data, urlResponse) = try await session.data(for: request)
        guard let http = urlResponse as? HTTPURLResponse else { throw RemoteClientError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            if let envelope = try? JSONDecoder.remoteProtocol.decode(RemoteEnvelope<Response>.self, from: data),
               let error = envelope.error {
                throw RemoteClientError.remoteError(error.code, error.message)
            }
            throw RemoteClientError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        let envelope = try JSONDecoder.remoteProtocol.decode(RemoteEnvelope<Response>.self, from: data)
        guard envelope.ok, let payload = envelope.data else { throw RemoteClientError.invalidResponse }
        return payload
    }
}

struct EmptyRemoteRequest: Codable, Equatable {}
```

- [ ] **Step 3: Add websocket wrapper**

Append to `Sources/Remote/RemoteClient.swift`:

```swift
final class RemoteURLSessionWebSocket: RemoteWebSocket {
    private let task: URLSessionWebSocketTask

    init(baseURL: URL, token: String, session: URLSession) {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.scheme = baseURL.scheme == "https" ? "wss" : "ws"
        components.path = "/ws/v1/mac"
        components.queryItems = [URLQueryItem(name: "token", value: token)]
        self.task = session.webSocketTask(with: components.url!)
        self.task.resume()
    }

    func receive() async throws -> RemoteRawWebSocketEvent {
        let message = try await task.receive()
        let data: Data
        switch message {
        case .data(let received):
            data = received
        case .string(let string):
            data = Data(string.utf8)
        @unknown default:
            throw RemoteClientError.invalidResponse
        }
        let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let type = raw?["type"] as? String else { throw RemoteClientError.invalidResponse }
        let requestId = raw?["request_id"] as? String
        let payloadObject = raw?["payload"] ?? [:]
        let payload = try JSONSerialization.data(withJSONObject: payloadObject)
        return RemoteRawWebSocketEvent(type: type, requestId: requestId, payload: payload)
    }

    func send<P: Codable & Equatable>(_ event: RemoteOutboundEvent<P>) async throws {
        let data = try JSONEncoder.remoteProtocol.encode(event)
        let text = String(data: data, encoding: .utf8) ?? "{}"
        try await task.send(.string(text))
    }

    func close() {
        task.cancel(with: .goingAway, reason: nil)
    }
}
```

- [ ] **Step 4: Build**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' build
```

Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Remote/RemoteCredentialStore.swift Sources/Remote/RemoteClient.swift
git commit -m "feat(remote): add remote protocol client"
```

Do not push.

## Task 8: Remote Controller State Machine

**Files:**
- Create: `Sources/Remote/RemoteController.swift`
- Create: `Tests/RemoteTests/RemoteControllerTests.swift`
- Modify: `Sources/App/AppModel.swift`
- Modify: `Sources/App/ContentView.swift`

- [ ] **Step 1: Write controller tests with fake client**

Create `Tests/RemoteTests/RemoteControllerTests.swift`:

```swift
import XCTest
@testable import nusto

final class RemoteControllerTests: XCTestCase {
    @MainActor
    func testApplySettingsSetsUnregisteredAndDisabledStates() {
        let controller = RemoteController(client: FakeRemoteClient())

        controller.apply(settings: .defaults)
        XCTAssertEqual(controller.snapshot.connectionState, .unregistered)

        var registered = SettingsModel.Remote.defaults
        registered.macDeviceId = "mac_1"
        registered.macAccessToken = "token"
        registered.enabled = false
        controller.apply(settings: registered)
        XCTAssertEqual(controller.snapshot.connectionState, .disabled)
    }

    @MainActor
    func testRegisterStoresReturnedCredentialAndEnablesRemote() async throws {
        let fake = FakeRemoteClient()
        let controller = RemoteController(client: fake)
        var saved: SettingsModel.Remote?
        controller.onSettingsChange = { saved = $0 }

        try await controller.register(
            settings: .defaults,
            inviteToken: "invite",
            deviceLabel: "Quying MacBook Pro"
        )

        XCTAssertEqual(saved?.macDeviceId, "mac_fake")
        XCTAssertEqual(saved?.macAccessToken, "token_fake")
        XCTAssertEqual(saved?.enabled, true)
    }
}

private final class FakeRemoteClient: RemoteClientProtocol {
    func register(baseURL: URL, inviteToken: String, deviceLabel: String) async throws -> RemoteRegisterResponse {
        RemoteRegisterResponse(macDeviceId: "mac_fake", macAccessToken: "token_fake", serverTime: "now")
    }

    func createPairingChallenge(baseURL: URL, token: String) async throws -> RemoteCreatePairingChallengeResponse {
        RemoteCreatePairingChallengeResponse(
            challengeId: "pair_fake",
            pairingUrl: "http://localhost:3000/pair/pair_fake?code=nusto_pair_fake",
            expiresAt: "2026-05-04T00:05:00.000Z"
        )
    }

    func approvePairing(baseURL: URL, token: String, challengeId: String, phoneDeviceId: String, label: String) async throws -> RemoteApprovePairingResponse {
        RemoteApprovePairingResponse(bindingId: "bind_fake", status: "approved")
    }

    func rejectPairing(baseURL: URL, token: String, challengeId: String) async throws {}

    func connectMacWebSocket(baseURL: URL, token: String) -> RemoteWebSocket {
        FakeWebSocket()
    }
}

private final class FakeWebSocket: RemoteWebSocket {
    func receive() async throws -> RemoteRawWebSocketEvent {
        try await Task.sleep(nanoseconds: 10_000_000)
        throw CancellationError()
    }

    func send<P>(_ event: RemoteOutboundEvent<P>) async throws where P : Decodable, P : Encodable, P : Equatable {}

    func close() {}
}
```

- [ ] **Step 2: Run failing controller tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/RemoteControllerTests
```

Expected: FAIL because `RemoteController` does not exist.

- [ ] **Step 3: Implement controller**

Create `Sources/Remote/RemoteController.swift`:

```swift
import Combine
import Foundation

@MainActor
final class RemoteController: ObservableObject {
    @Published private(set) var snapshot: RemoteControllerSnapshot = .unregistered

    let sessionRegistry: RemoteSessionRegistry
    var onSettingsChange: ((SettingsModel.Remote) -> Void)?

    private let client: RemoteClientProtocol
    private let snapshotter = RemoteScreenSnapshotter()
    private lazy var inputRouter = RemoteInputRouter(sessionRegistry: sessionRegistry)
    private var settings: SettingsModel.Remote = .defaults
    private var websocket: RemoteWebSocket?
    private var listenTask: Task<Void, Never>?
    private var publishTask: Task<Void, Never>?

    init(
        client: RemoteClientProtocol = RemoteClient(),
        sessionRegistry: RemoteSessionRegistry = RemoteSessionRegistry()
    ) {
        self.client = client
        self.sessionRegistry = sessionRegistry
    }

    func apply(settings: SettingsModel.Remote) {
        self.settings = settings
        if !isRegistered(settings) {
            stopConnection(state: .unregistered)
            return
        }
        if !settings.enabled {
            stopConnection(state: .disabled)
            return
        }
        startConnection()
    }

    func setEnabled(_ enabled: Bool) {
        var next = settings
        next.enabled = enabled
        onSettingsChange?(next)
        apply(settings: next)
    }

    func register(settings: SettingsModel.Remote, inviteToken: String, deviceLabel: String) async throws {
        guard let baseURL = URL(string: settings.serverBaseURL) else {
            throw RemoteClientError.invalidBaseURL
        }
        let response = try await client.register(
            baseURL: baseURL,
            inviteToken: inviteToken,
            deviceLabel: deviceLabel
        )
        var next = settings
        next.deviceLabel = deviceLabel
        next.macDeviceId = response.macDeviceId
        next.macAccessToken = response.macAccessToken
        next.enabled = true
        onSettingsChange?(next)
        apply(settings: next)
    }

    func createPairingChallenge() async {
        guard let baseURL = URL(string: settings.serverBaseURL),
              let token = settings.macAccessToken else { return }
        do {
            let response = try await client.createPairingChallenge(baseURL: baseURL, token: token)
            let formatter = ISO8601DateFormatter()
            guard let url = URL(string: response.pairingUrl),
                  let expiresAt = formatter.date(from: response.expiresAt) else { return }
            snapshot.pairingChallenge = RemotePairingChallenge(
                challengeId: response.challengeId,
                pairingURL: url,
                expiresAt: expiresAt
            )
        } catch {
            snapshot.connectionState = .error(error.localizedDescription)
        }
    }

    func approve(_ request: RemotePairingRequest) async {
        guard let baseURL = URL(string: settings.serverBaseURL),
              let token = settings.macAccessToken else { return }
        do {
            _ = try await client.approvePairing(
                baseURL: baseURL,
                token: token,
                challengeId: request.challengeId,
                phoneDeviceId: request.phoneDeviceId,
                label: request.displayName
            )
            snapshot.pendingPairingRequests.removeAll { $0.id == request.id }
            if !snapshot.connectedDeviceNames.contains(request.displayName) {
                snapshot.connectedDeviceNames.append(request.displayName)
            }
        } catch {
            snapshot.connectionState = .error(error.localizedDescription)
        }
    }

    func reject(_ request: RemotePairingRequest) async {
        guard let baseURL = URL(string: settings.serverBaseURL),
              let token = settings.macAccessToken else { return }
        do {
            try await client.rejectPairing(baseURL: baseURL, token: token, challengeId: request.challengeId)
            snapshot.pendingPairingRequests.removeAll { $0.id == request.id }
        } catch {
            snapshot.connectionState = .error(error.localizedDescription)
        }
    }

    private func startConnection() {
        guard websocket == nil,
              let baseURL = URL(string: settings.serverBaseURL),
              let token = settings.macAccessToken else { return }
        snapshot.connectionState = .connecting
        let socket = client.connectMacWebSocket(baseURL: baseURL, token: token)
        websocket = socket
        snapshot.connectionState = .connected
        listenTask = Task { await listen(socket) }
        publishTask = Task { await publishLoop(socket) }
    }

    private func stopConnection(state: RemoteConnectionState) {
        listenTask?.cancel()
        publishTask?.cancel()
        websocket?.close()
        listenTask = nil
        publishTask = nil
        websocket = nil
        snapshot.connectionState = state
        snapshot.aiSessionCount = 0
    }

    private func listen(_ socket: RemoteWebSocket) async {
        while !Task.isCancelled {
            do {
                let event = try await socket.receive()
                handle(event)
            } catch is CancellationError {
                return
            } catch {
                snapshot.connectionState = .error(error.localizedDescription)
                return
            }
        }
    }

    private func handle(_ event: RemoteRawWebSocketEvent) {
        switch event.type {
        case "pairing.requested":
            if let payload = try? JSONDecoder.remoteProtocol.decode(RemotePairingRequestedPayload.self, from: event.payload) {
                let date = ISO8601DateFormatter().date(from: payload.requestedAt) ?? Date()
                snapshot.pendingPairingRequests.append(RemotePairingRequest(
                    challengeId: payload.challengeId,
                    phoneDeviceId: payload.phoneDeviceId,
                    displayName: payload.displayName,
                    userAgent: payload.userAgent,
                    requestedAt: date
                ))
            }
        case "phone.input.submit":
            if let payload = try? JSONDecoder.remoteProtocol.decode(RemotePhoneInputSubmit.self, from: event.payload) {
                _ = inputRouter.route(payload, remoteEnabled: settings.enabled)
            }
        default:
            break
        }
    }

    private func publishLoop(_ socket: RemoteWebSocket) async {
        while !Task.isCancelled {
            await publishOnce(socket)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private func publishOnce(_ socket: RemoteWebSocket) async {
        let sessions = sessionRegistry.currentAISessions()
        snapshot.aiSessionCount = sessions.count
        try? await socket.send(RemoteOutboundEvent(
            type: "session.list.replace",
            requestId: "req_sessions_\(Date().timeIntervalSince1970)",
            payload: RemoteSessionListReplace(sessions: sessions)
        ))
        let active = Set(sessions.map(\.sessionId))
        snapshotter.prune(activeSessionIds: active)
        for session in sessions {
            guard let handle = sessionRegistry.handle(forSessionId: session.sessionId),
                  let output = snapshotter.makeSnapshot(sessionId: session.sessionId, handle: handle) else {
                continue
            }
            try? await socket.send(RemoteOutboundEvent(
                type: "session.output.append",
                requestId: "req_output_\(session.sessionId)_\(output.seq)",
                payload: output
            ))
        }
    }

    private func isRegistered(_ settings: SettingsModel.Remote) -> Bool {
        settings.macDeviceId?.isEmpty == false && settings.macAccessToken?.isEmpty == false
    }
}
```

- [ ] **Step 4: Wire controller into AppModel**

In `Sources/App/AppModel.swift`, add:

```swift
let remote = RemoteController()
```

In `init`, after `self.settings = settingsStore.load()`:

```swift
remote.onSettingsChange = { [weak self] remote in
    self?.settings.remote = remote
    self?.saveState()
}
remote.apply(settings: self.settings.remote)
```

Inside the existing `$settings.sink`, add:

```swift
self?.remote.apply(settings: new.remote)
```

- [ ] **Step 5: Register live terminal panes from ContentView**

Modify the `PaneTreeView` call in `Sources/App/ContentView.swift`:

```swift
PaneTreeView(
    root: workspace.paneTree.root,
    focusedPaneId: workspace.paneTree.focusedPaneId,
    reduceMotion: appModel.settings.appearance.reduceMotion,
    onPaneFocus: { paneId in
        appModel.workspaces.focusPane(paneId, in: workspace.id)
    },
    onTerminalReady: { pane, view in
        appModel.remote.sessionRegistry.upsertTerminal(
            RemoteTerminalHandle.live(paneId: pane.id, title: pane.title, view: view)
        )
    },
    onTerminalRemoved: { paneId in
        appModel.remote.sessionRegistry.removeTerminal(paneId: paneId)
    }
)
```

- [ ] **Step 6: Run controller tests and build**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/RemoteControllerTests
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' build
```

Expected: PASS.

- [ ] **Step 7: Commit**

```bash
git add Sources/Remote/RemoteController.swift Tests/RemoteTests/RemoteControllerTests.swift Sources/App/AppModel.swift Sources/App/ContentView.swift
git commit -m "feat(remote): add remote controller"
```

Do not push.

## Task 9: Remote Settings Pane and QR Pairing UI

**Files:**
- Create: `Sources/Remote/UI/RemoteSettingsPane.swift`
- Modify: `Sources/Settings/UI/SettingsRoot.swift`

- [ ] **Step 1: Add Remote pane registry**

Modify `SettingsPane` in `Sources/Settings/UI/SettingsRoot.swift`:

```swift
enum SettingsPane: String, CaseIterable, Identifiable {
    case general, appearance, terminal, shortcuts, atlas, quota, remote, about
```

Add cases:

```swift
case .remote: "Remote"
```

```swift
case .remote: "antenna.radiowaves.left.and.right"
```

In `detail`:

```swift
case .remote: RemoteSettingsPane()
```

Add search row:

```swift
.init(id: "remote.pairing",
      label: "Remote pairing",
      keywords: ["phone", "qr", "pair", "url", "invite"],
      pane: .remote),
```

- [ ] **Step 2: Create QR helper and settings pane**

Create `Sources/Remote/UI/RemoteSettingsPane.swift`:

```swift
import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

struct RemoteSettingsPane: View {
    @EnvironmentObject var appModel: AppModel
    @State private var inviteToken = ""
    @State private var deviceLabel = Host.current().localizedName ?? "nusto Mac"
    @State private var isRegistering = false

    var body: some View {
        SettingsPaneShell(title: "Remote") {
            if appModel.settings.remote.macAccessToken == nil {
                registrationCard
            } else {
                connectionCard
                pairingCard
                approvalsCard
            }
        }
    }

    private var registrationCard: some View {
        SettingsRowCard(label: "Register this Mac") {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Remote server URL", text: Binding(
                    get: { appModel.settings.remote.serverBaseURL },
                    set: { appModel.settings.remote.serverBaseURL = $0 }
                ))
                TextField("Device label", text: $deviceLabel)
                SecureField("Invite token", text: $inviteToken)
                Button(isRegistering ? "Registering..." : "Register Mac") {
                    Task { await register() }
                }
                .disabled(isRegistering || inviteToken.isEmpty)
            }
            .textFieldStyle(.roundedBorder)
        }
    }

    private var connectionCard: some View {
        SettingsRowCard(label: "Connection") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Remote enabled", isOn: Binding(
                    get: { appModel.settings.remote.enabled },
                    set: { appModel.remote.setEnabled($0) }
                ))
                Text(statusText)
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
                Text(appModel.settings.remote.serverBaseURL)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Palette.subtleText)
            }
        }
    }

    private var pairingCard: some View {
        SettingsRowCard(label: "Pair a phone") {
            VStack(alignment: .leading, spacing: 10) {
                Button("Generate pairing QR") {
                    Task { await appModel.remote.createPairingChallenge() }
                }
                if let challenge = appModel.remote.snapshot.pairingChallenge {
                    HStack(alignment: .top, spacing: 12) {
                        QRCodeView(text: challenge.pairingURL.absoluteString)
                            .frame(width: 128, height: 128)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Pairing code")
                                .font(Typography.tag)
                                .foregroundColor(Palette.subtleText)
                            Text(challenge.pairingCode)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(Palette.foreground)
                            Button("Copy URL") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(challenge.pairingURL.absoluteString, forType: .string)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var approvalsCard: some View {
        if !appModel.remote.snapshot.pendingPairingRequests.isEmpty {
            SettingsRowCard(label: "Pending approval") {
                ForEach(appModel.remote.snapshot.pendingPairingRequests) { request in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(request.displayName)
                            .font(Typography.body)
                            .foregroundColor(Palette.foreground)
                        Text(request.userAgent)
                            .font(Typography.tag)
                            .foregroundColor(Palette.subtleText)
                        HStack {
                            Button("Approve") { Task { await appModel.remote.approve(request) } }
                            Button("Reject") { Task { await appModel.remote.reject(request) } }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private var statusText: String {
        switch appModel.remote.snapshot.connectionState {
        case .unregistered: "Not registered"
        case .disabled: "Remote is disabled"
        case .connecting: "Connecting..."
        case .connected: "Connected"
        case .disconnecting: "Disconnecting..."
        case .error(let message): message
        }
    }

    private func register() async {
        isRegistering = true
        defer { isRegistering = false }
        do {
            try await appModel.remote.register(
                settings: appModel.settings.remote,
                inviteToken: inviteToken,
                deviceLabel: deviceLabel
            )
            inviteToken = ""
        } catch {
            appModel.remote.setEnabled(false)
        }
    }
}

struct QRCodeView: View {
    let text: String

    var body: some View {
        if let image = makeImage() {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .background(Color.white)
        } else {
            Rectangle().fill(Palette.surface)
        }
    }

    private func makeImage() -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
```

- [ ] **Step 3: Build**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' build
```

Expected: PASS.

- [ ] **Step 4: Commit**

```bash
git add Sources/Remote/UI/RemoteSettingsPane.swift Sources/Settings/UI/SettingsRoot.swift
git commit -m "feat(remote): add remote settings pane"
```

Do not push.

## Task 10: Main Window Remote Status Icon

**Files:**
- Create: `Sources/Remote/UI/RemoteStatusButton.swift`
- Modify: `Sources/Window/MainWindowController.swift`

- [ ] **Step 1: Create Terminal Signal icon and popover**

Create `Sources/Remote/UI/RemoteStatusButton.swift`:

```swift
import AppKit
import SwiftUI

struct RemoteStatusButton: View {
    @ObservedObject var controller: RemoteController
    @State private var isPopoverPresented = false

    var body: some View {
        Button {
            isPopoverPresented.toggle()
        } label: {
            TerminalSignalIcon(state: controller.snapshot.connectionState)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $isPopoverPresented) {
            RemoteStatusPopover(controller: controller)
                .frame(width: 230)
        }
        .help("Remote")
    }
}

struct TerminalSignalIcon: View {
    let state: RemoteConnectionState

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                Circle()
                    .fill(Palette.cyan.opacity(isActive ? 0.10 : 0.035))
                    .overlay(Circle().strokeBorder(Palette.cyan.opacity(isActive ? 0.32 : 0.12), lineWidth: 1))
                VStack(spacing: 1) {
                    RoundedRectangle(cornerRadius: 2)
                        .stroke(Palette.cyan.opacity(isActive ? 0.95 : 0.35), lineWidth: 1.4)
                        .frame(width: 11, height: 7)
                    Path { path in
                        path.move(to: CGPoint(x: 7, y: 16))
                        path.addQuadCurve(to: CGPoint(x: 19, y: 16), control: CGPoint(x: 13, y: 11))
                    }
                    .stroke(Palette.cyan.opacity(isActive ? 0.85 : 0.30), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
                    .frame(width: 26, height: 8)
                }
            }
            .frame(width: 26, height: 26)

            statusDot
                .offset(x: -2, y: -2)
        }
    }

    @ViewBuilder
    private var statusDot: some View {
        switch state {
        case .connecting, .disconnecting:
            ProgressView().controlSize(.mini).frame(width: 8, height: 8)
        case .connected:
            Circle().fill(Palette.success).frame(width: 6, height: 6)
        case .error:
            Circle().fill(Palette.alertRed).frame(width: 6, height: 6)
        default:
            Circle().fill(Palette.mutedText).frame(width: 5, height: 5)
        }
    }

    private var isActive: Bool {
        switch state {
        case .connected, .connecting, .disconnecting: true
        default: false
        }
    }
}

struct RemoteStatusPopover: View {
    @ObservedObject var controller: RemoteController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Remote")
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { isEnabled },
                    set: { controller.setEnabled($0) }
                ))
                .labelsHidden()
                .disabled(isTransitioning)
            }
            Text(statusText)
                .font(Typography.tag)
                .foregroundColor(statusColor)
            if !controller.snapshot.connectedDeviceNames.isEmpty {
                ForEach(controller.snapshot.connectedDeviceNames, id: \.self) { name in
                    HStack {
                        Circle().fill(Palette.success).frame(width: 5, height: 5)
                        Text(name).font(Typography.tag).foregroundColor(Palette.foreground)
                    }
                }
            }
            Text("\(controller.snapshot.aiSessionCount) AI terminals available")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
            Button("Remote Settings") {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
            .buttonStyle(.borderless)
            .foregroundColor(Palette.cyan)
        }
        .padding(12)
        .background(Palette.background)
    }

    private var isEnabled: Bool {
        switch controller.snapshot.connectionState {
        case .connected, .connecting, .disconnecting: true
        default: false
        }
    }

    private var isTransitioning: Bool {
        switch controller.snapshot.connectionState {
        case .connecting, .disconnecting: true
        default: false
        }
    }

    private var statusText: String {
        switch controller.snapshot.connectionState {
        case .unregistered: "Register in Settings"
        case .disabled: "Remote is off"
        case .connecting: "Connecting..."
        case .connected: "Connected"
        case .disconnecting: "Disconnecting..."
        case .error(let message): message
        }
    }

    private var statusColor: Color {
        switch controller.snapshot.connectionState {
        case .connected: Palette.success
        case .error: Palette.alertRed
        case .connecting, .disconnecting: Palette.warning
        default: Palette.subtleText
        }
    }
}
```

- [ ] **Step 2: Add titlebar accessory**

Modify `Sources/Window/MainWindowController.swift` in `addQuotaBarAccessory()`:

```swift
let host = NSHostingView(
    rootView: HStack(spacing: 10) {
        RemoteStatusButton(controller: appModel.remote)
        QuotaBarView(poller: appModel.quotaPoller)
    }
)
host.sizingOptions = []
host.frame = NSRect(x: 0, y: 0, width: 420, height: 28)
```

Keep the existing accessory setup around this changed host.

- [ ] **Step 3: Build**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' build
```

Expected: PASS.

- [ ] **Step 4: Commit**

```bash
git add Sources/Remote/UI/RemoteStatusButton.swift Sources/Window/MainWindowController.swift
git commit -m "feat(remote): add titlebar remote control"
```

Do not push.

## Task 11: End-to-End Verification and Polish

**Files:**
- No planned file changes. Verification fixes must name exact files in the fix commit.

- [ ] **Step 1: Run all remote and settings tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/RemoteProtocolTests \
  -only-testing:nustoTests/RemoteSessionRegistryTests \
  -only-testing:nustoTests/RemoteInputRouterTests \
  -only-testing:nustoTests/RemoteScreenSnapshotterTests \
  -only-testing:nustoTests/RemoteControllerTests \
  -only-testing:nustoTests/SettingsModelTests
```

Expected: PASS.

- [ ] **Step 2: Run full test suite**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' test
```

Expected: PASS. If unrelated pre-existing failures appear, capture their test names and error messages in the final report.

- [ ] **Step 3: Run app build**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' build
```

Expected: PASS.

- [ ] **Step 4: Manual remote smoke test with local server**

In `/Users/quying/work/gitlab/nusto-remote`, run:

```bash
pnpm install
pnpm test
pnpm dev
```

In another terminal in `/Users/quying/work/gitlab/nusto-remote`, create an invite:

```bash
pnpm cli invite create --label "nusto local Mac" --ttl 3600 --uses 1
```

Then in nusto:

1. Open Settings -> Remote.
2. Register with `http://localhost:3000` and the invite token.
3. Confirm the main-window Terminal Signal icon switches to connected.
4. Open a terminal pane and run `claude` or `codex`.
5. Generate pairing QR.
6. Open the pairing URL in a browser or phone.
7. Request approval.
8. Approve in Remote Settings.
9. Confirm the phone UI sees one AI session and visible screen text.
10. Send text, enter, and escape from the phone.
11. Open a plain shell pane and confirm it is absent from the phone session list.

- [ ] **Step 5: Commit final verification fixes**

If verification required fixes:

```bash
git add <fixed-files>
git commit -m "fix(remote): polish remote verification issues"
```

If no fixes were needed, do not create an empty commit.

Do not push.

## Self-Review Checklist

- Spec coverage:
  - Registration UI: Task 1, Task 7, Task 8, Task 9.
  - Persistent remote lifecycle: Task 8.
  - Main Terminal Signal icon and popover: Task 10.
  - Settings Remote pane with staged UI: Task 9.
  - Manual pairing approval: Task 8, Task 9.
  - AI-only pane publishing: Task 4, Task 5, Task 8.
  - Visible screen snapshots: Task 3, Task 6, Task 8.
  - Text/enter/escape only: Task 2, Task 3, Task 6.
  - JSON token storage behind a boundary: Task 1, Task 7.
  - Local commits only: every commit step says do not push.
- No `stop` support is introduced.
- Ordinary shell panes are filtered before session publish and input route.
- The plan requires build/test verification before completion.
