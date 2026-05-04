# Nusto Titlebar Quota Remote Pane Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement the approved titlebar pseudo-fullscreen, compact quota/remote titlebar UI, quota visibility setting, Remote display gate, and split-pane terminal remount layout fix.

**Architecture:** Keep persistent user choices in `SettingsModel`, keep titlebar composition owned by `MainWindowController`, and keep feature-specific rendering in `QuotaBarView` and `RemoteStatusButton`. The pane bug fix is geometry-only: reuse the existing cached `GhosttyTerminalView` and `TerminalSurface`, then coalesce size/scale refreshes after remounts.

**Tech Stack:** Swift, SwiftUI, AppKit `NSWindow`/`NSView`, GhosttyKit-backed `GhosttyTerminalView`, XCTest.

---

## File Structure

- `Sources/Settings/SettingsModel.swift`: add `SettingsModel.Quota` with `showInTitlebar`, decode old settings files safely, and encode the new section.
- `Tests/SettingsTests/SettingsModelTests.swift`: verify default quota visibility, round-trip persistence, and backward-compatible decoding.
- `Sources/Quota/QuotaThresholds.swift`: add reusable per-percentage color bands shared by quota labels.
- `Tests/QuotaTests/QuotaThresholdsTests.swift`: verify quota band thresholds.
- `Sources/Quota/UI/QuotaBarView.swift`: replace text-only quota with the selected compact glyph row, add hover opacity, and keep click-to-settings behavior.
- `Sources/Window/MainWindowController.swift`: compose the titlebar accessory from app settings, hide quota/remote according to approved rules, shrink the accessory width, and install pseudo-fullscreen double-click handling.
- `Sources/Remote/UI/RemoteStatusButton.swift`: replace the SF Symbol with the Terminal Signal vector icon and state badge/spinner rendering.
- `Tests/RemoteTests/RemoteStatusPresentationTests.swift`: verify titlebar visibility is tied to `remote.enabled` and state tint semantics remain stable.
- `Sources/Window/PseudoFullscreenController.swift`: create a small testable frame toggle helper.
- `Tests/AppTests/PseudoFullscreenControllerTests.swift`: verify enter/restore behavior with visible frames and invalid saved frames.
- `Sources/Terminal/GhosttyTerminalView.swift`: add coalesced geometry refresh after remount without recreating the terminal surface.
- `Sources/Terminal/TerminalPane.swift`: call the refresh when returning a cached terminal view and from updates.
- `Tests/WorkspaceTests/WorkspaceControllerTests.swift`: add a disposal-focused regression test around split versus close lifecycle where possible through registry ids.

---

### Task 1: Add Quota Visibility Settings

**Files:**
- Modify: `Sources/Settings/SettingsModel.swift`
- Modify: `Tests/SettingsTests/SettingsModelTests.swift`

- [ ] **Step 1: Write failing tests for quota settings defaults, round trip, and old-file decode**

Add these tests to `SettingsModelTests`:

```swift
func testDefaultSettings_showQuotaInTitlebar() {
    let s = SettingsModel.defaults
    XCTAssertTrue(s.quota.showInTitlebar)
}

func testQuotaSettings_roundTrip() throws {
    var s = SettingsModel.defaults
    s.quota.showInTitlebar = false

    let data = try JSONEncoder().encode(s)
    let decoded = try JSONDecoder().decode(SettingsModel.self, from: data)

    XCTAssertFalse(decoded.quota.showInTitlebar)
}

func testSettings_decodesOlderFileWithoutQuota() throws {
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
      },
      "remote" : {
        "enabled" : false,
        "serverBaseURL" : "http://localhost:3000",
        "deviceLabel" : "Test Mac",
        "macDeviceId" : null,
        "macAccessToken" : null
      }
    }
    """.data(using: .utf8)!

    let decoded = try JSONDecoder().decode(SettingsModel.self, from: json)
    XCTAssertTrue(decoded.quota.showInTitlebar)
}
```

- [ ] **Step 2: Run the failing settings tests**

Run:

```bash
swift test --filter SettingsModelTests
```

Expected: compile fails because `SettingsModel` has no `quota` member.

- [ ] **Step 3: Implement `SettingsModel.Quota`**

Update `SettingsModel` so the top section reads:

```swift
struct SettingsModel: Codable, Equatable {
    var appearance: Appearance
    var atlas: AtlasScope
    var remote: Remote
    var quota: Quota

    static let defaults = SettingsModel(
        appearance: .defaults,
        atlas: .defaults,
        remote: .defaults,
        quota: .defaults
    )

    init(
        appearance: Appearance,
        atlas: AtlasScope = .defaults,
        remote: Remote = .defaults,
        quota: Quota = .defaults
    ) {
        self.appearance = appearance
        self.atlas = atlas
        self.remote = remote
        self.quota = quota
    }

    /// Tolerate older settings files by filling defaults for sections added later.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.appearance = try c.decode(Appearance.self, forKey: .appearance)
        self.atlas = (try? c.decode(AtlasScope.self, forKey: .atlas)) ?? .defaults
        self.remote = (try? c.decode(Remote.self, forKey: .remote)) ?? .defaults
        self.quota = (try? c.decode(Quota.self, forKey: .quota)) ?? .defaults
    }

    enum CodingKeys: String, CodingKey { case appearance, atlas, remote, quota }
```

Add this section below `Remote`:

```swift
    struct Quota: Codable, Equatable {
        var showInTitlebar: Bool

        static let defaults = Quota(showInTitlebar: true)
    }
```

- [ ] **Step 4: Run the settings tests**

Run:

```bash
swift test --filter SettingsModelTests
```

Expected: all `SettingsModelTests` pass.

- [ ] **Step 5: Commit settings persistence**

```bash
git add Sources/Settings/SettingsModel.swift Tests/SettingsTests/SettingsModelTests.swift
git commit -m "feat(settings): persist quota titlebar visibility"
```

---

### Task 2: Implement Compact Quota Titlebar UI and Setting Toggle

**Files:**
- Modify: `Sources/Quota/QuotaThresholds.swift`
- Modify: `Tests/QuotaTests/QuotaThresholdsTests.swift`
- Modify: `Sources/Quota/UI/QuotaBarView.swift`
- Modify: `Sources/Quota/UI/QuotaSettingsPane.swift`
- Modify: `Sources/Window/MainWindowController.swift`

- [ ] **Step 1: Write failing threshold color tests**

Add these tests to `QuotaThresholdsTests`:

```swift
func testColorForPercentage_usesContextBands() {
    XCTAssertEqual(QuotaThresholds.tintColor(forPercentage: 10), Palette.cyan)
    XCTAssertEqual(QuotaThresholds.tintColor(forPercentage: 40), Palette.success)
    XCTAssertEqual(QuotaThresholds.tintColor(forPercentage: 70), Color(red: 255/255, green: 209/255, blue: 102/255))
    XCTAssertEqual(QuotaThresholds.tintColor(forPercentage: 88), Color(red: 255/255, green: 161/255, blue: 74/255))
    XCTAssertEqual(QuotaThresholds.tintColor(forPercentage: 96), Color(red: 255/255, green: 81/255, blue: 81/255))
}

func testColorForMissingPercentage_isMuted() {
    XCTAssertEqual(QuotaThresholds.tintColor(forPercentage: nil), Palette.subtleText)
}
```

- [ ] **Step 2: Run the failing quota tests**

Run:

```bash
swift test --filter QuotaThresholdsTests
```

Expected: compile fails because `tintColor(forPercentage:)` does not exist.

- [ ] **Step 3: Implement per-percentage quota color bands**

Update `QuotaThresholds` to:

```swift
enum QuotaThresholds {
    static let redPercentage: Double = 90
    static let greenTint = Palette.success
    static let redTint = Palette.alertRed
    static let warnTint = Color(red: 255/255, green: 209/255, blue: 102/255)
    static let hotTint = Color(red: 255/255, green: 161/255, blue: 74/255)
    static let dangerTint = Color(red: 255/255, green: 81/255, blue: 81/255)

    static func isAtRisk(_ snap: QuotaSnapshot) -> Bool {
        let claudeAtRisk = (snap.claude?.fiveHour?.usedPercentage ?? 0) >= redPercentage
                       || (snap.claude?.sevenDay?.usedPercentage ?? 0) >= redPercentage
        let codexAtRisk = (snap.codex?.windows ?? []).contains { $0.usedPercentage >= redPercentage }
        return claudeAtRisk || codexAtRisk
    }

    static func tintColor(_ snap: QuotaSnapshot) -> Color {
        isAtRisk(snap) ? redTint : greenTint
    }

    static func tintColor(forPercentage percent: Double?) -> Color {
        guard let percent else { return Palette.subtleText }
        switch percent {
        case ..<30: return Palette.cyan
        case ..<65: return Palette.success
        case ..<85: return warnTint
        case ..<95: return hotTint
        default: return dangerTint
        }
    }
}
```

- [ ] **Step 4: Run threshold tests**

Run:

```bash
swift test --filter QuotaThresholdsTests
```

Expected: all threshold tests pass.

- [ ] **Step 5: Rewrite `QuotaBarView` as the selected glyph row**

Replace `QuotaBarView` with this implementation:

```swift
import SwiftUI

struct QuotaBarView: View {
    @ObservedObject var poller: QuotaPoller
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 7) {
            if let c = poller.snapshot.claude {
                AIIcon(kind: .claudeCode)
                    .frame(width: 17, height: 17)
                quotaPair(
                    first: c.fiveHour?.usedPercentage,
                    second: c.sevenDay?.usedPercentage
                )
            }

            if poller.snapshot.claude != nil, poller.snapshot.codex != nil {
                Rectangle()
                    .fill(Color.white.opacity(0.10))
                    .frame(width: 1, height: 12)
            }

            if let cx = poller.snapshot.codex {
                AIIcon(kind: .codex)
                    .frame(width: 17, height: 17)
                quotaPair(
                    first: codexWindow(cx, minutes: 300)?.usedPercentage,
                    second: codexWindow(cx, minutes: 10080)?.usedPercentage
                )
            }
        }
        .font(.system(size: 12, weight: .semibold, design: .monospaced))
        .padding(.leading, 8)
        .padding(.trailing, 2)
        .frame(height: 24, alignment: .trailing)
        .opacity(isHovered ? 0.96 : 0.46)
        .animation(.easeInOut(duration: 0.14), value: isHovered)
        .help(detailedTooltip)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture {
            NSApp.sendAction(NSSelectorFromString("showSettingsWindow:"), to: nil, from: nil)
        }
    }

    private func quotaPair(first: Double?, second: Double?) -> some View {
        HStack(spacing: 3) {
            quotaNumber(first)
            Text("/")
                .foregroundColor(Palette.foreground.opacity(0.32))
            quotaNumber(second)
        }
    }

    private func quotaNumber(_ percent: Double?) -> some View {
        Text(percent.map { "\(Int($0.rounded()))%" } ?? "--")
            .foregroundColor(QuotaThresholds.tintColor(forPercentage: percent))
    }

    private func codexWindow(_ snap: CodexUsageSnapshot, minutes: Int) -> CodexUsageWindow? {
        snap.windows.first(where: { $0.windowMinutes == minutes })
    }

    private var detailedTooltip: String {
        var lines: [String] = []
        if let c = poller.snapshot.claude {
            if let fh = c.fiveHour { lines.append("Claude 5h: \(fh.roundedUsedPercentage)%") }
            if let sd = c.sevenDay { lines.append("Claude 7d: \(sd.roundedUsedPercentage)%") }
        }
        if let cx = poller.snapshot.codex {
            for w in cx.windows {
                lines.append("Codex \(w.label): \(w.roundedUsedPercentage)%")
            }
        }
        return lines.isEmpty ? "Click to open Settings" : lines.joined(separator: "\n")
    }
}
```

- [ ] **Step 6: Add the Quota settings toggle**

In `QuotaSettingsPane`, add this card at the top of `SettingsPaneShell` before the tracker sections:

```swift
SettingsSection(label: "Titlebar") {
    SettingsRowCard(
        label: "Show quota in titlebar",
        content: {
            Text("Keep Claude and Codex usage visible in the window titlebar.")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
        },
        trailing: {
            Toggle("", isOn: Binding(
                get: { appModel.settings.quota.showInTitlebar },
                set: {
                    appModel.settings.quota.showInTitlebar = $0
                    appModel.saveState()
                }
            ))
            .labelsHidden()
        }
    )
}
```

- [ ] **Step 7: Gate the quota view in the titlebar accessory**

In `MainWindowController.addQuotaBarAccessory()`, replace the current `rootView` with this helper view:

```swift
let host = NSHostingView(
    rootView: TitlebarAccessoryView(appModel: appModel)
        .environmentObject(appModel)
)
```

Add this nested view inside `MainWindowController`:

```swift
private struct TitlebarAccessoryView: View {
    @ObservedObject var appModel: AppModel

    var body: some View {
        HStack(spacing: 6) {
            if appModel.settings.quota.showInTitlebar {
                QuotaBarView(poller: appModel.quotaPoller)
            }
            if appModel.settings.remote.enabled {
                RemoteStatusButton(controller: appModel.remote)
            }
        }
        .frame(height: 28, alignment: .trailing)
    }
}
```

Set the hosting view frame narrower:

```swift
host.frame = NSRect(x: 0, y: 0, width: 250, height: 28)
```

- [ ] **Step 8: Run quota and settings tests**

Run:

```bash
swift test --filter Quota
swift test --filter SettingsModelTests
```

Expected: all tests pass.

- [ ] **Step 9: Commit quota titlebar work**

```bash
git add Sources/Quota/QuotaThresholds.swift Tests/QuotaTests/QuotaThresholdsTests.swift Sources/Quota/UI/QuotaBarView.swift Sources/Quota/UI/QuotaSettingsPane.swift Sources/Window/MainWindowController.swift
git commit -m "feat(quota): compact titlebar usage display"
```

---

### Task 3: Implement Remote Titlebar Gate and Terminal Signal Icon

**Files:**
- Modify: `Sources/Remote/UI/RemoteStatusButton.swift`
- Modify: `Sources/Window/MainWindowController.swift`
- Modify: `Tests/RemoteTests/RemoteStatusPresentationTests.swift`

- [ ] **Step 1: Write failing Remote titlebar presentation tests**

Add these tests to `RemoteStatusPresentationTests`:

```swift
func testTitlebarButtonVisibilityFollowsRemoteEnabled() {
    XCTAssertFalse(RemoteStatusPresentation.showsTitlebarButton(remoteEnabled: false))
    XCTAssertTrue(RemoteStatusPresentation.showsTitlebarButton(remoteEnabled: true))
}

func testTitlebarTintUsesConnectionState() {
    XCTAssertEqual(RemoteStatusPresentation.titlebarTint(for: .connected), Palette.cyan)
    XCTAssertEqual(RemoteStatusPresentation.titlebarTint(for: .connecting), Palette.warning)
    XCTAssertEqual(RemoteStatusPresentation.titlebarTint(for: .disconnecting), Palette.warning)
    XCTAssertEqual(RemoteStatusPresentation.titlebarTint(for: .error("x")), Palette.alertRed)
    XCTAssertEqual(RemoteStatusPresentation.titlebarTint(for: .disabled), Palette.subtleText)
    XCTAssertEqual(RemoteStatusPresentation.titlebarTint(for: .unregistered), Palette.subtleText)
}
```

- [ ] **Step 2: Run failing Remote presentation tests**

Run:

```bash
swift test --filter RemoteStatusPresentationTests
```

Expected: compile fails because `showsTitlebarButton` and `titlebarTint` do not exist.

- [ ] **Step 3: Add titlebar helpers to `RemoteStatusPresentation`**

Add these methods:

```swift
    static func showsTitlebarButton(remoteEnabled: Bool) -> Bool {
        remoteEnabled
    }

    @MainActor
    static func titlebarTint(for state: RemoteConnectionState) -> Color {
        switch state {
        case .connected:
            Palette.cyan
        case .connecting, .disconnecting:
            Palette.warning
        case .error:
            Palette.alertRed
        case .unregistered, .disabled:
            Palette.subtleText
        }
    }
```

- [ ] **Step 4: Replace the Remote button icon with Terminal Signal rendering**

In `RemoteStatusButton`, replace the current `Image(systemName:)` label content with:

```swift
ZStack(alignment: .topTrailing) {
    TerminalSignalIcon()
        .stroke(
            RemoteStatusPresentation.titlebarTint(for: controller.snapshot.connectionState),
            style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round)
        )
        .frame(width: 15, height: 15)

    switch controller.snapshot.connectionState {
    case .connecting, .disconnecting:
        SpinnerDot()
            .frame(width: 6, height: 6)
            .offset(x: -1, y: 1)
    case .error:
        Circle()
            .fill(Palette.alertRed)
            .frame(width: 6, height: 6)
            .offset(x: -1, y: 1)
    default:
        if RemoteStatusPresentation.needsAttention(controller.snapshot) {
            Circle()
                .fill(Palette.warning)
                .frame(width: 6, height: 6)
                .offset(x: -1, y: 1)
        }
    }
}
.frame(width: 24, height: 24)
.background(
    RoundedRectangle(cornerRadius: 5)
        .fill(titlebarBackground)
)
.contentShape(Rectangle())
```

Add these private helpers in `RemoteStatusButton`:

```swift
private var titlebarBackground: Color {
    switch controller.snapshot.connectionState {
    case .connected, .connecting, .disconnecting:
        Color.white.opacity(0.045)
    case .error:
        Palette.alertRed.opacity(0.06)
    case .unregistered, .disabled:
        Color.clear
    }
}
```

Add these private views at file scope:

```swift
private struct TerminalSignalIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        let ox = rect.minX
        let oy = rect.minY

        p.addRoundedRect(
            in: CGRect(x: ox + 0.12 * w, y: oy + 0.25 * h, width: 0.40 * w, height: 0.48 * h),
            cornerSize: CGSize(width: 1.6, height: 1.6)
        )
        p.move(to: CGPoint(x: ox + 0.24 * w, y: oy + 0.40 * h))
        p.addLine(to: CGPoint(x: ox + 0.34 * w, y: oy + 0.50 * h))
        p.addLine(to: CGPoint(x: ox + 0.24 * w, y: oy + 0.60 * h))

        p.move(to: CGPoint(x: ox + 0.62 * w, y: oy + 0.26 * h))
        p.addQuadCurve(
            to: CGPoint(x: ox + 0.62 * w, y: oy + 0.74 * h),
            control: CGPoint(x: ox + 0.78 * w, y: oy + 0.50 * h)
        )
        p.move(to: CGPoint(x: ox + 0.78 * w, y: oy + 0.14 * h))
        p.addQuadCurve(
            to: CGPoint(x: ox + 0.78 * w, y: oy + 0.86 * h),
            control: CGPoint(x: ox + 1.00 * w, y: oy + 0.50 * h)
        )
        return p
    }
}

private struct SpinnerDot: View {
    @State private var rotation: Double = 0

    var body: some View {
        Circle()
            .trim(from: 0.15, to: 0.86)
            .stroke(Palette.warning, style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
            .rotationEffect(.degrees(rotation))
            .onAppear {
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
                    rotation = 360
                }
            }
    }
}
```

- [ ] **Step 5: Ensure `MainWindowController` uses the enabled gate**

In the `TitlebarAccessoryView` from Task 2, keep this Remote condition:

```swift
if RemoteStatusPresentation.showsTitlebarButton(remoteEnabled: appModel.settings.remote.enabled) {
    RemoteStatusButton(controller: appModel.remote)
}
```

- [ ] **Step 6: Run Remote tests**

Run:

```bash
swift test --filter RemoteStatusPresentationTests
```

Expected: all Remote presentation tests pass.

- [ ] **Step 7: Commit Remote titlebar work**

```bash
git add Sources/Remote/UI/RemoteStatusButton.swift Sources/Window/MainWindowController.swift Tests/RemoteTests/RemoteStatusPresentationTests.swift
git commit -m "feat(remote): show titlebar control only when enabled"
```

---

### Task 4: Add Titlebar Double-Click Pseudo-Fullscreen

**Files:**
- Create: `Sources/Window/PseudoFullscreenController.swift`
- Create: `Tests/AppTests/PseudoFullscreenControllerTests.swift`
- Modify: `Sources/Window/MainWindowController.swift`

- [ ] **Step 1: Write tests for pure frame toggle behavior**

Create `Tests/AppTests/PseudoFullscreenControllerTests.swift`:

```swift
import AppKit
import XCTest
@testable import nusto

final class PseudoFullscreenControllerTests: XCTestCase {
    func testEnterStoresOriginalAndReturnsVisibleFrame() {
        var state = PseudoFullscreenState()
        let original = NSRect(x: 120, y: 140, width: 900, height: 620)
        let visible = NSRect(x: 0, y: 25, width: 1440, height: 875)

        let next = state.nextFrame(current: original, visibleFrame: visible, fallbackFrame: original)

        XCTAssertEqual(next, visible)
        XCTAssertTrue(state.isExpanded)
    }

    func testSecondToggleRestoresOriginalFrame() {
        var state = PseudoFullscreenState()
        let original = NSRect(x: 120, y: 140, width: 900, height: 620)
        let visible = NSRect(x: 0, y: 25, width: 1440, height: 875)

        _ = state.nextFrame(current: original, visibleFrame: visible, fallbackFrame: original)
        let restored = state.nextFrame(current: visible, visibleFrame: visible, fallbackFrame: original)

        XCTAssertEqual(restored, original)
        XCTAssertFalse(state.isExpanded)
    }

    func testRestoreFallsBackWhenSavedFrameIsEmpty() {
        var state = PseudoFullscreenState(savedFrame: .zero)
        let current = NSRect(x: 0, y: 25, width: 1440, height: 875)
        let fallback = NSRect(x: 220, y: 180, width: 1000, height: 700)

        let restored = state.nextFrame(current: current, visibleFrame: current, fallbackFrame: fallback)

        XCTAssertEqual(restored, fallback)
        XCTAssertFalse(state.isExpanded)
    }
}
```

- [ ] **Step 2: Run failing pseudo-fullscreen tests**

Run:

```bash
swift test --filter PseudoFullscreenControllerTests
```

Expected: compile fails because `PseudoFullscreenState` does not exist.

- [ ] **Step 3: Implement the pure toggle state**

Create `Sources/Window/PseudoFullscreenController.swift`:

```swift
import AppKit

struct PseudoFullscreenState {
    private(set) var savedFrame: NSRect?

    init(savedFrame: NSRect? = nil) {
        self.savedFrame = savedFrame
    }

    var isExpanded: Bool { savedFrame != nil }

    mutating func nextFrame(current: NSRect, visibleFrame: NSRect, fallbackFrame: NSRect) -> NSRect {
        if let savedFrame {
            self.savedFrame = nil
            return savedFrame.isEmpty ? fallbackFrame : savedFrame
        }
        savedFrame = current
        return visibleFrame
    }
}
```

- [ ] **Step 4: Run pseudo-fullscreen tests**

Run:

```bash
swift test --filter PseudoFullscreenControllerTests
```

Expected: tests pass.

- [ ] **Step 5: Install a titlebar double-click local monitor**

In `MainWindowController`, add a stored property:

```swift
private var pseudoFullscreenState = PseudoFullscreenState()
private var titlebarDoubleClickMonitor: Any?
```

After `addQuotaBarAccessory()` in `init`, call:

```swift
installTitlebarDoubleClickHandler()
```

Add this method:

```swift
private func installTitlebarDoubleClickHandler() {
    guard let window else { return }
    titlebarDoubleClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self, weak window] event in
        guard let self, let window, event.window === window else { return event }
        guard event.clickCount == 2, self.isTitlebarDoubleClick(event, in: window) else { return event }
        self.togglePseudoFullscreen()
        return nil
    }
}
```

Add this method:

```swift
private func isTitlebarDoubleClick(_ event: NSEvent, in window: NSWindow) -> Bool {
    guard let contentView = window.contentView else { return false }
    let point = contentView.convert(event.locationInWindow, from: nil)
    let titlebarHeight: CGFloat = 36
    let inTitlebarY = contentView.bounds.height - point.y <= titlebarHeight
    let inAccessoryX = point.x >= contentView.bounds.width - 280
    return inTitlebarY && !inAccessoryX
}
```

Add this method:

```swift
private func togglePseudoFullscreen() {
    guard let window else { return }
    let current = window.frame
    let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? current
    let fallback = NSRect(x: current.midX - 500, y: current.midY - 350, width: 1000, height: 700)
    let next = pseudoFullscreenState.nextFrame(
        current: current,
        visibleFrame: visible,
        fallbackFrame: fallback
    )
    window.setFrame(next, display: true, animate: true)
}
```

Add cleanup so the monitor is removed:

```swift
deinit {
    if let titlebarDoubleClickMonitor {
        NSEvent.removeMonitor(titlebarDoubleClickMonitor)
    }
}
```

- [ ] **Step 6: Run window tests and a build**

Run:

```bash
swift test --filter PseudoFullscreenControllerTests
swift test --filter AppModelTests
swift build
```

Expected: tests and build pass.

- [ ] **Step 7: Commit pseudo-fullscreen work**

```bash
git add Sources/Window/PseudoFullscreenController.swift Tests/AppTests/PseudoFullscreenControllerTests.swift Sources/Window/MainWindowController.swift
git commit -m "feat(window): toggle pseudo fullscreen from titlebar"
```

---

### Task 5: Refresh Cached Ghostty View Geometry After Pane Remount

**Files:**
- Modify: `Sources/Terminal/GhosttyTerminalView.swift`
- Modify: `Sources/Terminal/TerminalPane.swift`
- Modify: `Tests/WorkspaceTests/WorkspaceControllerTests.swift`

- [ ] **Step 1: Add a lifecycle regression test for split versus close**

Add this test to `WorkspaceControllerTests`:

```swift
func testSplitDoesNotDisposeExistingPaneIds() {
    let ctrl = WorkspaceController()
    guard let workspaceId = ctrl.activeId,
          let workspace = ctrl.workspaces.first(where: { $0.id == workspaceId }),
          let originalPaneId = workspace.paneTree.focusedPaneId
    else {
        XCTFail("Expected initial workspace and focused pane")
        return
    }

    ctrl.splitFocusedRight(in: workspaceId)

    let updated = ctrl.workspaces.first(where: { $0.id == workspaceId })
    XCTAssertTrue(updated?.paneTree.allPaneIds.contains(originalPaneId) == true)
    XCTAssertEqual(updated?.paneTree.leafCount, 2)
}

func testCloseFocusedPaneRemovesOnePaneIdFromTree() {
    let ctrl = WorkspaceController()
    guard let workspaceId = ctrl.activeId else {
        XCTFail("Expected initial workspace")
        return
    }

    ctrl.splitFocusedRight(in: workspaceId)
    let before = ctrl.workspaces.first(where: { $0.id == workspaceId })?.paneTree.leafCount
    ctrl.closeFocusedPane(in: workspaceId)
    let after = ctrl.workspaces.first(where: { $0.id == workspaceId })?.paneTree.leafCount

    XCTAssertEqual(before, 2)
    XCTAssertEqual(after, 1)
}
```

- [ ] **Step 2: Run workspace tests**

Run:

```bash
swift test --filter WorkspaceControllerTests
```

Expected: tests pass before the layout fix. These tests protect the existing split/close lifecycle while the geometry fix is added.

- [ ] **Step 3: Add coalesced geometry refresh to `GhosttyTerminalView`**

In `GhosttyTerminalView`, add a property near `private var surface`:

```swift
private var refreshScheduled = false
```

Add this method:

```swift
func refreshLayoutAfterRemount() {
    guard !refreshScheduled else { return }
    refreshScheduled = true
    DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.refreshScheduled = false
        self.needsLayout = true
        self.layoutSubtreeIfNeeded()
        self.layer?.frame = self.bounds
        self.applyCurrentSizeAndScale()
    }
}
```

Override `layout()`:

```swift
override func layout() {
    super.layout()
    layer?.frame = bounds
    applyCurrentSizeAndScale()
}
```

Update `viewDidMoveToWindow()`:

```swift
override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil {
        createSurfaceIfNeeded()
        refreshLayoutAfterRemount()
    }
}
```

Leave `createSurfaceIfNeeded()` unchanged so it still guards on `surface == nil`. This is the line that prevents terminal restarts.

- [ ] **Step 4: Refresh cached views from `TerminalPane` without recreating them**

In `TerminalPane.makeNSView`, update the cached-view branch:

```swift
if let existing = PaneTerminalRegistry.shared.view(for: pane.id) {
    existing.onMouseDown = { onClick() }
    existing.refreshLayoutAfterRemount()
    onTerminalReady(pane.id, existing)
    return existing
}
```

In `TerminalPane.updateNSView`, append:

```swift
nsView.refreshLayoutAfterRemount()
```

Do not unregister or dispose anything from `dismantleNSView`.

- [ ] **Step 5: Run lifecycle tests and build**

Run:

```bash
swift test --filter WorkspaceControllerTests
swift test --filter PaneTreeTests
swift build
```

Expected: tests and build pass.

- [ ] **Step 6: Manually verify split does not restart terminals**

Run the app from Xcode or the existing local launch workflow. Then verify:

```text
1. In a terminal pane, run: echo ORIGINAL_PID=$$; printf 'line\n%.0s' {1..8}
2. Split right.
3. Confirm the left pane still shows the same ORIGINAL_PID line and prior output.
4. Run: echo AFTER_SPLIT_PID=$$
5. Confirm AFTER_SPLIT_PID matches ORIGINAL_PID.
6. Confirm terminal text is aligned at the top-left of the left pane and cursor is not drawn at a stale y position.
7. Split down and repeat the alignment check.
8. Close the new sibling and confirm the original pane remains alive.
```

Expected: no shell restart, no scrollback reset, no visual displacement.

- [ ] **Step 7: Commit pane remount geometry fix**

```bash
git add Sources/Terminal/GhosttyTerminalView.swift Sources/Terminal/TerminalPane.swift Tests/WorkspaceTests/WorkspaceControllerTests.swift
git commit -m "fix(pane): refresh terminal geometry after remount"
```

---

### Task 6: Final Integration Verification

**Files:**
- No source edits expected unless verification finds a defect.

- [ ] **Step 1: Run the focused test suite**

Run:

```bash
swift test --filter SettingsModelTests
swift test --filter Quota
swift test --filter Remote
swift test --filter PseudoFullscreenControllerTests
swift test --filter Pane
swift test --filter Workspace
```

Expected: all focused tests pass.

- [ ] **Step 2: Run a full build**

Run:

```bash
swift build
```

Expected: build succeeds.

- [ ] **Step 3: Perform UI smoke verification**

Verify these behaviors in the running app:

```text
1. Settings icon is absent from the titlebar.
2. Quota appears by default as Claude/Codex glyph row.
3. Quota dims by default and brightens on hover.
4. Turning off "Show quota in titlebar" hides quota.
5. Remote is hidden while Remote enabled is off.
6. Turning Remote enabled on shows the Terminal Signal button.
7. Remote button state colors and badges match connecting/connected/pending/error where those states can be simulated.
8. Double-clicking the titlebar fills the screen visibleFrame but does not enter macOS fullscreen.
9. Double-clicking again restores the original window frame.
10. Splitting panes does not restart the original terminal and does not displace terminal content.
```

- [ ] **Step 4: Commit any verification fixes**

If verification required source changes, commit them:

```bash
git status --short
git add Sources Tests
git commit -m "fix: polish titlebar integration"
```

If no source changes were needed, record the verification result in the final handoff without creating an empty commit.

---

## Self-Review Notes

- Spec coverage: Tasks cover quota persistence and UI, Remote enabled-gated titlebar UI, Settings icon removal, pseudo-fullscreen, and the split-pane no-restart geometry fix.
- Placeholder scan: no task contains open-ended implementation placeholders.
- Type consistency: `SettingsModel.Quota.showInTitlebar`, `RemoteStatusPresentation.showsTitlebarButton(remoteEnabled:)`, `RemoteStatusPresentation.titlebarTint(for:)`, and `GhosttyTerminalView.refreshLayoutAfterRemount()` are introduced before later tasks use them.
