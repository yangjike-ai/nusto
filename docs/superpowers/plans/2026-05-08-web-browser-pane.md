# Web Browser Pane Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship the WKWebView-based browser pane (visible to user, driveable by agent) per spec `docs/superpowers/specs/2026-05-08-web-browser-pane-design.md` on branch `feat/web-browser-pane`.

**Architecture:** 8 phases, each phase ends with at least one commit and produces working software.

- Phases 1–4 deliver a usable user-facing browser (open, navigate, see, close, persist).
- Phases 5–7 add agent control (Unix socket + verbs + `nusto-mcp` binary).
- Phase 8 polishes and smoke-tests end to end.

**Tech stack:** Swift 5.10 (strict concurrency complete), SwiftUI, AppKit (`NSViewRepresentable` for `WKWebView`), `Network` framework (Unix socket), Swift Package (`nusto-mcp` binary), XCTest.

**Build commands:**
- Regenerate Xcode project: `xcodegen`
- Build: `xcodebuild -scheme nusto -configuration Debug build -destination 'generic/platform=macOS' | tail -40`
- Test: `xcodebuild -scheme nusto test -destination 'platform=macOS' | tail -60`

**Conventions observed:**
- All new Swift files start with the AGPL-3.0 header (see `Sources/Pane/Pane.swift:1-15`).
- Tests live under `Tests/<Module>Tests/`, use `@testable import Nusto`.
- Commit messages follow `feat(scope): summary`, `style(scope): ...`, `chore(scope): ...` (see `git log -10`).

---

## Phase 1 · Browser pane scaffold (renders blank WKWebView)

### Task 1: Extend `Pane` model with browser state

**Files:**
- Modify: `Sources/Pane/Pane.swift`
- Test: `Tests/PaneTests/PaneBrowserStateTests.swift` (new)

- [ ] **Step 1: Write failing tests for `BrowserState` codable round-trip**

```swift
// Tests/PaneTests/PaneBrowserStateTests.swift
import XCTest
@testable import Nusto

final class PaneBrowserStateTests: XCTestCase {
    func testFreeBrowserCodableRoundTrip() throws {
        let pane = Pane(kind: .browser, browser: .init(url: "https://example.com", owner: .free))
        let data = try JSONEncoder().encode(pane)
        let decoded = try JSONDecoder().decode(Pane.self, from: data)
        XCTAssertEqual(decoded.browser?.url, "https://example.com")
        XCTAssertEqual(decoded.browser?.owner, .free)
    }

    func testBondedBrowserCodableRoundTrip() throws {
        let sid = UUID()
        let pane = Pane(kind: .browser, browser: .init(url: "https://x", owner: .agent(sid)))
        let decoded = try JSONDecoder().decode(Pane.self, from: try JSONEncoder().encode(pane))
        XCTAssertEqual(decoded.browser?.owner, .agent(sid))
    }

    func testTerminalPaneEncodesNoBrowserField() throws {
        let pane = Pane(kind: .terminal)
        let json = String(data: try JSONEncoder().encode(pane), encoding: .utf8)!
        XCTAssertFalse(json.contains("\"browser\""))
    }
}
```

- [ ] **Step 2: Run tests, confirm they fail**

`xcodebuild -scheme nusto test -only-testing:nustoTests/PaneBrowserStateTests | tail -30`

- [ ] **Step 3: Implement `BrowserState` and add to `Pane`**

In `Sources/Pane/Pane.swift`:

```swift
struct Pane: Identifiable, Equatable, Codable {
    // ...existing fields...
    var browser: BrowserState?

    struct BrowserState: Equatable, Codable {
        var url: String
        var owner: Owner

        enum Owner: Equatable, Codable {
            case agent(UUID)
            case free

            // Encode as { "type": "agent", "sessionId": "..." } | { "type": "free" }
            private enum CodingKeys: String, CodingKey { case type, sessionId }
            // ...standard tagged-union encoding...
        }
    }
}
```

Encode `Pane.browser` only when `kind == .browser` (omit otherwise to keep terminal-pane JSON unchanged). Use a custom `encode(to:)` that conditionally writes the field.

- [ ] **Step 4: Verify tests pass**

- [ ] **Step 5: Commit**

```
feat(pane): add browser state model with owner tagged-union
```

### Task 2: Add `Sources/Browser/` to `project.yml` and stub `BrowserPane`

**Files:**
- Modify: `project.yml`
- Create: `Sources/Browser/BrowserPane.swift`

- [ ] **Step 1: Add path to nusto target sources** in `project.yml` after `Sources/Pane/ContextPopover`:

```yaml
      - path: Sources/Browser
```

- [ ] **Step 2: Create stub `BrowserPane.swift` with WKWebView wrapper**

```swift
// Sources/Browser/BrowserPane.swift
import SwiftUI
import WebKit

struct BrowserPane: NSViewRepresentable {
    let pane: Pane
    let onWebViewReady: (WKWebView) -> Void

    private static let sharedProcessPool = WKProcessPool()

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.processPool = Self.sharedProcessPool
        let webView = WKWebView(frame: .zero, configuration: config)
        if #available(macOS 13.3, *) {
            webView.isInspectable = true
        }
        if let urlString = pane.browser?.url, let url = URL(string: urlString) {
            webView.load(URLRequest(url: url))
        }
        DispatchQueue.main.async { onWebViewReady(webView) }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        // Updates handled via BrowserRegistry → WKWebView reference, not via state diffing here.
    }
}
```

- [ ] **Step 3: Run `xcodegen` and build**

`xcodegen && xcodebuild -scheme nusto build | tail -20`

- [ ] **Step 4: Commit**

```
feat(browser): scaffold BrowserPane wrapping WKWebView with shared process pool
```

### Task 3: Add `BrowserRegistry` (workspace-wide registry)

**Files:**
- Create: `Sources/Browser/BrowserRegistry.swift`
- Test: `Tests/PaneTests/BrowserRegistryTests.swift`

Mirror `PaneTerminalRegistry` semantics (key: pane UUID → cached `WKWebView`). Stays singleton-like via `static let shared`.

- [ ] **Step 1: Write failing test for register / lookup / unregister**

```swift
final class BrowserRegistryTests: XCTestCase {
    func testRegisterAndLookup() {
        let reg = BrowserRegistry()
        let id = UUID()
        let webView = WKWebView()
        reg.register(paneId: id, webView: webView)
        XCTAssertTrue(reg.webView(for: id) === webView)
    }

    func testUnregister() {
        let reg = BrowserRegistry()
        let id = UUID()
        reg.register(paneId: id, webView: WKWebView())
        reg.unregister(paneId: id)
        XCTAssertNil(reg.webView(for: id))
    }
}
```

- [ ] **Step 2: Implement registry**

```swift
@MainActor
final class BrowserRegistry: ObservableObject {
    static let shared = BrowserRegistry()
    private var webViews: [UUID: WKWebView] = [:]

    func register(paneId: UUID, webView: WKWebView) { webViews[paneId] = webView }
    func unregister(paneId: UUID) { webViews.removeValue(forKey: paneId) }
    func webView(for paneId: UUID) -> WKWebView? { webViews[paneId] }
    var allPaneIds: [UUID] { Array(webViews.keys) }
}
```

- [ ] **Step 3: Pass tests, commit**

```
feat(browser): add BrowserRegistry for pane-id ↔ WKWebView lookup
```

### Task 4: Render switch in `PaneTreeView`

**Files:**
- Modify: `Sources/Pane/PaneTreeView.swift`

- [ ] **Step 1: Inside the `.leaf(let pane)` case, branch on `pane.kind`** at line 41:

```swift
case .leaf(let pane):
    let exitedState = runtimeRegistry.exitedStateByPaneId[pane.id]
    // ...existing...
    return AnyView(
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                switch pane.kind {
                case .terminal:
                    // existing TerminalPane block — unchanged
                case .browser:
                    BrowserPane(pane: pane, onWebViewReady: { webView in
                        BrowserRegistry.shared.register(paneId: pane.id, webView: webView)
                    })
                    .onTapGesture { onPaneFocus(pane.id) }
                }
                // search overlay, exited bar, etc. only apply to terminal — guard with kind
            }
            // ...
            // PaneFooterBar replaced for browser by BrowserFooterBar (Task 7)
            if pane.kind == .terminal {
                PaneFooterBar(paneId: pane.id)
            }
        }
        .focusDim(...)
    )
```

- [ ] **Step 2: Build, run app, ⌘D to split, manually convert one pane to .browser via debugger or temporary test seam, verify blank WKWebView renders**

(Manual smoke; real entry points come in Phase 4.)

- [ ] **Step 3: Commit**

```
feat(pane): render BrowserPane when pane.kind == .browser
```

### Task 5: Phase 1 commit checkpoint

- [ ] **Step 1: Verify build is green:** `xcodebuild -scheme nusto build | tail -5` shows "BUILD SUCCEEDED"
- [ ] **Step 2: Verify all existing + new tests still pass:** `xcodebuild -scheme nusto test | tail -10`

---

## Phase 2 · Browser chrome (footer with nav + URL)

### Task 6: `BrowserFooterBar` component

**Files:**
- Create: `Sources/Browser/BrowserChrome/BrowserFooterBar.swift`

- [ ] **Step 1: Implement the footer bar** mirroring `PaneFooterBar` styling primitives:

Reference the purple stroke from `Sources/Pane/PaneFooterBar.swift:209-223` (the `RoundedRectangle(cornerRadius: r)` + `.strokeBorder(Color(red: 160/255, green: 140/255, blue: 255/255).opacity(0.20), lineWidth: 1)`). Reuse the same backdrop blur and corner radius.

```swift
// Sources/Browser/BrowserChrome/BrowserFooterBar.swift
import SwiftUI
import WebKit

struct BrowserFooterBar: View {
    let pane: Pane
    @ObservedObject private var registry: BrowserRegistry = .shared
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var currentURL: String = ""
    @State private var showingEditPopover = false

    var body: some View {
        HStack(spacing: 8) {
            // Owner swatch slot — empty for now (Phase 3 fills it)
            Color.clear.frame(width: 3)

            NavigationButtons(
                canGoBack: canGoBack,
                canGoForward: canGoForward,
                onBack: { registry.webView(for: pane.id)?.goBack() },
                onForward: { registry.webView(for: pane.id)?.goForward() },
                onReload: { registry.webView(for: pane.id)?.reload() }
            )

            URLRow(url: currentURL, onClick: { showingEditPopover = true })
                .popover(isPresented: $showingEditPopover, arrowEdge: .bottom) {
                    URLEditPopover(initial: currentURL) { newURL in
                        if let url = URL(string: newURL),
                           let webView = registry.webView(for: pane.id) {
                            webView.load(URLRequest(url: url))
                        }
                        showingEditPopover = false
                    }
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(red: 160/255, green: 140/255, blue: 255/255).opacity(0.20), lineWidth: 1)
        )
        .onAppear { observeWebView() }
    }

    private func observeWebView() {
        guard let webView = registry.webView(for: pane.id) else { return }
        // Use KVO via NSKeyValueObservation, or simpler: poll on update via Combine timer.
        // Concrete impl: set up observers for url, canGoBack, canGoForward in a helper class
        // owned by BrowserFooterBar via @StateObject.
        // For first cut, use a tiny ObservableObject wrapper.
    }
}
```

The KVO observation should live in a small `@StateObject` helper because `@State` doesn't observe foreign objects. Concretely, create `BrowserFooterObserver` in the same file:

```swift
@MainActor
final class BrowserFooterObserver: ObservableObject {
    @Published var url: String = ""
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isLoading = false

    private var observers: [NSKeyValueObservation] = []

    func attach(_ webView: WKWebView) {
        observers = [
            webView.observe(\.url, options: [.initial, .new]) { [weak self] wv, _ in
                Task { @MainActor in self?.url = wv.url?.absoluteString ?? "" }
            },
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] wv, _ in
                Task { @MainActor in self?.canGoBack = wv.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] wv, _ in
                Task { @MainActor in self?.canGoForward = wv.canGoForward }
            },
            webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] wv, _ in
                Task { @MainActor in self?.isLoading = wv.isLoading }
            }
        ]
    }

    deinit { observers.forEach { $0.invalidate() } }
}
```

Replace `@State` properties on `BrowserFooterBar` with `@StateObject var observer = BrowserFooterObserver()`. Call `observer.attach(webView)` in `.onAppear`.

- [ ] **Step 2: Wire `BrowserFooterBar` into `PaneTreeView`** (Task 4 left a TODO):

```swift
if pane.kind == .terminal {
    PaneFooterBar(paneId: pane.id)
} else {
    BrowserFooterBar(pane: pane)
}
```

- [ ] **Step 3: Build & smoke check:** browser pane shows footer with grey nav buttons (disabled), empty URL row.

- [ ] **Step 4: Commit**

```
feat(browser): footer bar with nav buttons and URL row
```

### Task 7: Implement `NavigationButtons` and `URLRow` subviews

**Files:**
- Create: `Sources/Browser/BrowserChrome/NavigationButtons.swift`
- Create: `Sources/Browser/BrowserChrome/URLRow.swift`

- [ ] **Step 1: `NavigationButtons` view**

```swift
struct NavigationButtons: View {
    let canGoBack: Bool
    let canGoForward: Bool
    let onBack: () -> Void
    let onForward: () -> Void
    let onReload: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            navButton("◀", enabled: canGoBack, action: onBack)
            navButton("▶", enabled: canGoForward, action: onForward)
            navButton("↻", enabled: true, action: onReload)
        }
    }

    private func navButton(_ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(label).font(.system(size: 11, design: .monospaced)) }
            .buttonStyle(.plain)
            .opacity(enabled ? 0.85 : 0.35)
            .disabled(!enabled)
    }
}
```

- [ ] **Step 2: `URLRow` view** — shows favicon (from WKWebView later) + host + path with click-to-open editor

```swift
struct URLRow: View {
    let url: String
    let onClick: () -> Void

    var body: some View {
        Button(action: onClick) {
            HStack(spacing: 6) {
                Image(systemName: "globe").font(.system(size: 10)).opacity(0.5)
                Text(displayString)
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    private var displayString: String {
        guard let parsed = URL(string: url), let host = parsed.host else { return url }
        return host + (parsed.path.isEmpty ? "" : parsed.path)
    }
}
```

- [ ] **Step 3: Commit**

```
feat(browser): nav buttons + URL row subviews
```

### Task 8: `URLEditPopover`

**Files:**
- Create: `Sources/Browser/BrowserChrome/URLEditPopover.swift`

- [ ] **Step 1: Frosted popover with autofocus, enter to navigate, escape to dismiss**

```swift
struct URLEditPopover: View {
    let initial: String
    let onSubmit: (String) -> Void

    @State private var text: String = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            TextField("https://...", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: .monospaced))
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(minWidth: 360)
                .focused($focused)
                .onSubmit {
                    let normalized = normalize(text)
                    onSubmit(normalized)
                }
                .onAppear {
                    text = initial
                    focused = true
                }
                .onExitCommand { onSubmit(initial) }   // escape
        }
        .background(.ultraThinMaterial)
    }

    private func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://") && !s.isEmpty { s = "https://" + s }
        return s
    }
}
```

- [ ] **Step 2: Test normalize logic**

```swift
final class URLEditNormalizationTests: XCTestCase {
    func testAddsHttpsForBareDomain() {
        XCTAssertEqual(URLEditPopover.normalize("example.com"), "https://example.com")
    }
    func testKeepsScheme() {
        XCTAssertEqual(URLEditPopover.normalize("http://x.com"), "http://x.com")
    }
}
```

(Refactor `normalize` to `static func` to make it testable.)

- [ ] **Step 3: Commit**

```
feat(browser): URL edit popover with auto-https normalization
```

### Task 9: Loading progress visualization

**Files:**
- Modify: `Sources/Browser/BrowserChrome/BrowserFooterBar.swift`

- [ ] **Step 1: Add a thin loading dot or line** at top of footer when `observer.isLoading == true`. Keep it 1.5pt tall, animated horizontal sweep (or a pulsing dot near the URL row). Concrete pick: a 1.5pt indeterminate bar at the very top of the footer (analogous to `PaneProgressLine`).

Implement as overlay aligned `.top` on the footer container.

- [ ] **Step 2: Commit**

```
feat(browser): loading progress strip atop footer
```

---

## Phase 3 · Owner swatch + ownership transfer

### Task 10: Add session hue palette to Aesthetic

**Files:**
- Modify: `Sources/Aesthetic/Palette.swift`
- Create: `Sources/Browser/SessionHue.swift`
- Test: `Tests/AestheticTests/SessionHueTests.swift`

- [ ] **Step 1: Test deterministic hue assignment**

```swift
final class SessionHueTests: XCTestCase {
    func testStableForSameSessionId() {
        let id = UUID()
        XCTAssertEqual(SessionHue.color(for: id), SessionHue.color(for: id))
    }
    func testPaletteCycles() {
        // 7th distinct session should map to one of 6 colors (palette has 6)
        let ids = (0..<10).map { _ in UUID() }
        let colors = ids.map(SessionHue.color(for:))
        let unique = Set(colors.map { $0.description })
        XCTAssertLessThanOrEqual(unique.count, 6)
    }
}
```

- [ ] **Step 2: Implement `SessionHue`** in `Sources/Browser/SessionHue.swift`:

```swift
import SwiftUI

enum SessionHue {
    static let palette: [Color] = [
        Color(red: 143/255, green: 184/255, blue: 154/255),  // sage
        Color(red: 200/255, green: 147/255, blue: 128/255),  // clay
        Color(red: 138/255, green: 164/255, blue: 192/255),  // slate
        Color(red: 176/255, green: 151/255, blue: 192/255),  // dusk
        Color(red: 168/255, green: 178/255, blue: 188/255),  // fog
        Color(red: 201/255, green: 182/255, blue: 139/255),  // sand
    ]

    static func color(for sessionId: UUID) -> Color {
        let bytes = withUnsafeBytes(of: sessionId.uuid) { Array($0) }
        let hash = bytes.reduce(0 as UInt) { ($0 &* 31) &+ UInt($1) }
        return palette[Int(hash % UInt(palette.count))]
    }
}
```

- [ ] **Step 3: Commit**

```
feat(aesthetic): session hue palette + deterministic assignment
```

### Task 11: `OwnerSwatch` view

**Files:**
- Create: `Sources/Browser/OwnerSwatch.swift`

- [ ] **Step 1: Implement view**

```swift
struct OwnerSwatch: View {
    let owner: Pane.BrowserState.Owner

    var body: some View {
        Group {
            switch owner {
            case .agent(let sid):
                Rectangle()
                    .fill(SessionHue.color(for: sid))
                    .frame(width: 3)
                    .shadow(color: SessionHue.color(for: sid).opacity(0.55), radius: 4)
            case .free:
                Color.clear.frame(width: 0)
            }
        }
    }
}
```

- [ ] **Step 2: Replace the placeholder `Color.clear.frame(width: 3)` slot in `BrowserFooterBar`** with `OwnerSwatch(owner: pane.browser?.owner ?? .free)`.

- [ ] **Step 3: Commit**

```
feat(browser): OwnerSwatch view in browser footer
```

### Task 12: Render swatch outside `focusDim` envelope

**Files:**
- Modify: `Sources/Pane/PaneTreeView.swift`

- [ ] **Step 1: Pull swatch out of `BrowserFooterBar`** (the version in the footer remains for layout placeholder spacing) and add an overlay swatch in `PaneTreeView` that sits on top of the focus-dimmed pane.

Conceptually:

```swift
ZStack(alignment: .bottomLeading) {
    paneContent.focusDim(isFocused: ..., reduceMotion: ...)
    if pane.kind == .browser, let owner = pane.browser?.owner, case .agent(let sid) = owner {
        Rectangle()
            .fill(SessionHue.color(for: sid))
            .frame(width: 3, height: footerHeight)
            .padding(.leading, 12)   // matches BrowserFooterBar leading inset
            .shadow(color: SessionHue.color(for: sid).opacity(0.55), radius: 4)
    }
}
```

The footer's internal `OwnerSwatch` becomes a **transparent spacer** of the same width so layout isn't disturbed. The visible swatch is the overlay.

- [ ] **Step 2: Apply same overlay to terminal panes when they have an AI session** (read `PaneAIRegistry.shared.aiKindByPaneId`). Get session ID via the same registry — if there's no per-pane session ID yet, derive a stable UUID from `paneId` (acceptable v1 fallback since each pane = one session in nusto's existing model).

- [ ] **Step 3: Manual verify** — open browser pane (after Task 18 lands, can manually create a `.browser` Pane via debugger): swatch should remain vivid when pane is unfocused.

- [ ] **Step 4: Commit**

```
feat(pane): swatch overlay escapes focusDim for permanent binding signal
```

### Task 13: Right-click swatch menu (hand / release)

**Files:**
- Create: `Sources/Browser/BrowserContextMenu.swift`
- Modify: `Sources/Browser/OwnerSwatch.swift` (add `.contextMenu`)

- [ ] **Step 1: Build context menu** with `Hand to <agent label>` items (one per active AI session in workspace) when free, and `Release` when owned.

```swift
struct OwnerContextMenu: View {
    let pane: Pane
    let availableAgents: [(sessionId: UUID, label: String)]
    let onHand: (UUID) -> Void
    let onRelease: () -> Void

    var body: some View {
        Group {
            switch pane.browser?.owner ?? .free {
            case .free:
                ForEach(availableAgents, id: \.sessionId) { agent in
                    Button("Hand to \(agent.label)") { onHand(agent.sessionId) }
                }
            case .agent:
                Button("Release") { onRelease() }
            }
        }
    }
}
```

- [ ] **Step 2: Wire from `BrowserFooterBar`** via `.contextMenu` modifier on the swatch area. Available agents come from `PaneAIRegistry.shared`; label = "claude (T1)" / "codex (T2)" using pane index.

- [ ] **Step 3: `onHand`/`onRelease` mutate workspace** via `WorkspaceController` (see how current code mutates panes — likely `WorkspaceController.update(paneId:transform:)`).

- [ ] **Step 4: Commit**

```
feat(browser): right-click swatch to hand / release ownership
```

### Task 14: Session ID source of truth

**Files:**
- Modify: `Sources/Sidebar/PaneAIRegistry.swift` (add agent session IDs if missing)
- Test: `Tests/SidebarTests/PaneAIRegistrySessionIdTests.swift`

- [ ] **Step 1: Inspect existing `PaneAIRegistry`** — does it already track a stable per-pane AI session ID? If yes, reuse. If no, add `aiSessionIdByPaneId: [UUID: UUID]` populated when an AI session is detected.

If the registry already gives us per-pane indicators, derive the session ID as `aiSessionIdByPaneId[paneId] ?? paneId` (fallback to pane id — acceptable since one pane = one session in v1).

- [ ] **Step 2: Tests for stability across registry mutations**

- [ ] **Step 3: Commit**

```
feat(sidebar): expose stable per-pane agent session id
```

---

## Phase 4 · Lifecycle & entry points

### Task 15: ⌘B opens new free browser pane

**Files:**
- Modify: `Sources/Shortcuts/ShortcutHandler.swift`
- Modify: `Sources/Workspace/WorkspaceController.swift` (add `spawnBrowserPane(near:url:)`)

- [ ] **Step 1: Add `WorkspaceController.spawnBrowserPane(near focused: UUID, url: String? = nil, owner: Pane.BrowserState.Owner = .free)`** — splits the focused pane (direction = longer dim) and inserts a new browser pane.

Mirror existing `spawnPane` / split logic. Test via `Tests/WorkspaceTests/`.

- [ ] **Step 2: Bind ⌘B in `ShortcutHandler`**

- [ ] **Step 3: Verify by running app, ⌘B → blank browser pane appears**

- [ ] **Step 4: Commit**

```
feat(shortcut): ⌘B opens new browser pane next to focused
```

### Task 16: Sidebar context menu "New Browser Pane"

**Files:**
- Modify: `Sources/Sidebar/WorkspaceTabRow.swift` or wherever workspace context menu lives

- [ ] Find existing context menu, add "New Browser Pane" item that calls the same `WorkspaceController.spawnBrowserPane`.

- [ ] **Commit**: `feat(sidebar): "New Browser Pane" workspace context menu`

### Task 17: target=_blank / window.open → same pane

**Files:**
- Modify: `Sources/Browser/BrowserPane.swift`

- [ ] **Step 1: Implement `WKUIDelegate.webView(_:createWebViewWith:for:windowFeatures:)`** to load the request in the same `WKWebView` rather than spawning a new one.

```swift
class BrowserPaneCoordinator: NSObject, WKUIDelegate, WKNavigationDelegate {
    weak var webView: WKWebView?

    func webView(_ webView: WKWebView, createWebViewWith config: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }
}
```

Wire via `webView.uiDelegate = coordinator`.

- [ ] **Step 2: Commit**

```
feat(browser): target=_blank loads in same pane (M1 model)
```

### Task 18: ⌘+click on link → split out new free pane

**Files:**
- Modify: `Sources/Browser/BrowserPane.swift` (coordinator)
- Modify: `Sources/Workspace/WorkspaceController.swift` (callback wire-up)

- [ ] **Step 1: Coordinator's `decidePolicyFor navigationAction`** — if `navigationAction.modifierFlags.contains(.command)` and the action came from a click, cancel the navigation and call the workspace controller to spawn a new free browser pane with the URL.

```swift
func webView(_ webView: WKWebView,
             decidePolicyFor navigationAction: WKNavigationAction,
             decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    if navigationAction.navigationType == .linkActivated,
       navigationAction.modifierFlags.contains(.command),
       let url = navigationAction.request.url {
        decisionHandler(.cancel)
        onCommandClickURL?(url)
    } else {
        decisionHandler(.allow)
    }
}
```

- [ ] **Step 2: Commit**

```
feat(browser): ⌘+click link splits out new free browser pane
```

### Task 19: Terminal close → close bonded browser

**Files:**
- Modify: `Sources/Workspace/WorkspaceController.swift`

- [ ] **Step 1: When closing a terminal pane**, find any browser pane with `owner = .agent(thatTerminalsSessionId)` and close it too.

- [ ] **Step 2: If the bonded browser has navigated past initial blank URL**, present a confirm sheet via `NSAlert` ("Close browser owned by claude (T1)?").

- [ ] **Step 3: Tests for the "close terminal removes its bonded browser" path**

- [ ] **Step 4: Commit**

```
feat(workspace): closing agent terminal closes bonded browser
```

### Task 20: DevTools (`isInspectable`, ⌥⌘I)

**Files:**
- Modify: `Sources/Browser/BrowserPane.swift` (already has `isInspectable`)
- Modify: `Sources/Shortcuts/ShortcutHandler.swift` (⌥⌘I)

- [ ] **Step 1: Bind ⌥⌘I**: when a browser pane is focused, toggle Web Inspector via private API or by setting `isInspectable` on/off (the inspector follows automatically when the user right-clicks; toggling the property is safest).

The most reliable way is to use the WebKit private API `_inspector` on Apple's docs — but that's private. Cleaner: rely on `isInspectable=true` (always on) and have ⌥⌘I instruct the user via a one-time toast: "Right-click → Inspect Element to open Web Inspector". This is acceptable v1 — the right-click already works.

If we want programmatic toggle, fall back to opening Safari Web Inspector via `NSWorkspace`:

```swift
// Programmatic toggle is non-trivial in public API. Document this as a v2 follow-up.
```

For v1, `isInspectable = true` plus right-click context menu is enough.

- [ ] **Step 2: Commit**

```
feat(browser): enable WKWebView inspector on macOS 13.3+
```

---

## Phase 5 · Persistence

### Task 21: Persist browser pane URL + owner in workspace tree

**Files:**
- Modify: `Sources/Workspace/WorkspacePersistence.swift`
- Test: `Tests/WorkspaceTests/WorkspacePersistenceBrowserTests.swift`

- [ ] **Step 1: Verify `Pane.BrowserState` already encodes correctly** (Task 1's tests confirm this for the `Pane` struct alone). Make sure `WorkspacePersistence` includes `browser` field in its serialized format.

- [ ] **Step 2: Test round-trip** — workspace with one terminal + one bonded browser saves and restores; orphaned session IDs (session no longer running) reset to `.free`.

```swift
func testOrphanedSessionResetsToFree() throws {
    let originalSessionId = UUID()
    let workspace = Workspace(...)  // with browser bonded to originalSessionId
    let saved = try persistence.encode(workspace)
    // simulate restart with no running sessions
    let restored = try persistence.decode(saved, runningSessionIds: [])
    let browserPane = restored.firstBrowserPane
    XCTAssertEqual(browserPane?.browser?.owner, .free)
}
```

- [ ] **Step 3: Implement orphan-reset logic** in the load path

- [ ] **Step 4: Commit**

```
feat(workspace): persist browser URL + owner; reset orphaned sessions to free
```

### Task 22: Hookup app launch → restore browser panes

**Files:**
- Modify: `Sources/App/AppModel.swift`

- [ ] **Step 1: After workspace tree loads**, iterate `.browser` panes and let the registry/render flow handle them. The render switch in PaneTreeView (Task 4) already loads `pane.browser?.url` on `makeNSView`.

- [ ] **Step 2: Verify** by manually editing `~/.nusto/workspaces.json` to include a browser pane and restarting the app.

- [ ] **Step 3: Commit (if any code changes were needed)**

```
chore(app): smoke test browser pane restore
```

---

## Phase 6 · Unix socket + verb implementations

### Task 23: `BrowserSocketServer` skeleton

**Files:**
- Create: `Sources/MCP/BrowserSocketServer.swift`
- Create: `Sources/MCP/JSONRPC.swift`
- Test: `Tests/AppTests/JSONRPCTests.swift`

- [ ] **Step 1: Tests for length-prefixed JSON-RPC framing**

```swift
final class JSONRPCFramingTests: XCTestCase {
    func testEncodeDecodeRoundTrip() throws {
        let request = JSONRPCRequest(id: 1, method: "browser_navigate", params: ["url": "x"])
        let bytes = try JSONRPCFramer.encode(request)
        let decoded = try JSONRPCFramer.decodeRequest(from: bytes)
        XCTAssertEqual(decoded.method, "browser_navigate")
    }
}
```

- [ ] **Step 2: Implement `JSONRPCFramer`** — a 4-byte big-endian length prefix followed by JSON body.

- [ ] **Step 3: Implement socket server skeleton** using `Network.framework` `NWListener` over `NWEndpoint.unix`:

```swift
@MainActor
final class BrowserSocketServer {
    private var listener: NWListener?
    let socketPath: URL

    init() {
        let dir = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/nusto/\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        self.socketPath = dir.appendingPathComponent("browser.sock")
    }

    func start() throws {
        let params = NWParameters()
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params)
        // Bind to Unix socket — Network.framework requires NWEndpoint.unix
        // ...
        self.listener = listener
        listener.start(queue: .main)
    }

    func stop() {
        listener?.cancel()
        try? FileManager.default.removeItem(at: socketPath.deletingLastPathComponent())
    }
}
```

Note: as of macOS 14, `NWListener` supports Unix domain sockets via `NWEndpoint.unix(path:)`. On macOS 13, use BSD `socket()` directly with `AF_UNIX`. Detect at runtime; provide a small `UnixSocketListener` shim.

- [ ] **Step 4: Commit**

```
feat(mcp): browser socket server skeleton with JSON-RPC framing
```

### Task 24: Verb dispatcher

**Files:**
- Create: `Sources/MCP/BrowserVerbs.swift`
- Test: `Tests/AppTests/BrowserVerbsDispatchTests.swift`

- [ ] **Step 1: Define verb registry**

```swift
@MainActor
struct BrowserVerbDispatcher {
    weak var registry: BrowserRegistry?
    weak var workspaceController: WorkspaceController?
    weak var aiRegistry: PaneAIRegistry?

    func dispatch(method: String, params: [String: Any], callerSessionId: UUID?) async -> JSONRPCResponse {
        switch method {
        case "browser_navigate":  return await navigate(params, callerSessionId)
        case "browser_back":      return await back(params, callerSessionId)
        // ...
        case "browser_list":      return await list()
        default:                  return .error(code: -32601, message: "Method not found")
        }
    }
}
```

- [ ] **Step 2: Helper for `resolveBrowserPaneId`** — implements ownership rules from spec.

- [ ] **Step 3: Tests for resolution rules** (using fakes for registry / workspace)

- [ ] **Step 4: Commit**

```
feat(mcp): verb dispatcher with ownership-based routing
```

### Task 25: Implement core navigation verbs

**Files:**
- Modify: `Sources/MCP/BrowserVerbs.swift`

- [ ] **Step 1: navigate / back / forward / reload / url / title / list**

For navigate auto-spawn behavior: if no bonded browser exists for caller and verb is `navigate`, spawn a new browser pane via `workspaceController.spawnBrowserPane(near: callerTerminalId, url: ..., owner: .agent(callerSessionId))`.

- [ ] **Step 2: Tests using a stub registry**

- [ ] **Step 3: Commit**

```
feat(mcp): navigate / back / forward / reload / url / title / list verbs
```

### Task 26: Implement DOM verbs (snapshot / click / fill / evaluate / screenshot)

**Files:**
- Modify: `Sources/MCP/BrowserVerbs.swift`
- Create: `Sources/MCP/AccessibilitySnapshot.swift`

- [ ] **Step 1: Define snapshot tree shape**

```swift
struct ASNode: Codable {
    let ref: String          // unique within current navigation
    let role: String
    let name: String?
    let value: String?
    let children: [ASNode]
}
```

- [ ] **Step 2: Implement via `WKWebView.evaluateJavaScript`** — inject a JS function that walks the DOM and returns a serialized tree:

```swift
let js = """
(function() {
    let counter = 0;
    function walk(node) {
        if (!node) return null;
        const ref = 'r' + (counter++);
        // ...build {ref, role, name, value, children}
    }
    return JSON.stringify(walk(document.body));
})();
"""
let result = try await webView.evaluateJavaScript(js)
```

- [ ] **Step 3: `click(ref)` / `fill(ref, text)`** — store the ref → element map in the JS context (use `data-nusto-ref` attribute set during snapshot), then run `document.querySelector('[data-nusto-ref="r3"]').click()`.

- [ ] **Step 4: `evaluate(js)`** — `webView.evaluateJavaScript(js)` and serialize result.

- [ ] **Step 5: `screenshot()`** — `WKWebView.takeSnapshot(with:completionHandler:)` returning PNG data.

- [ ] **Step 6: Commit**

```
feat(mcp): snapshot / click / fill / evaluate / screenshot verbs
```

### Task 27: ConsoleBuffer

**Files:**
- Create: `Sources/MCP/ConsoleBuffer.swift`
- Modify: `Sources/Browser/BrowserPane.swift` (inject user script at WKWebView creation)

- [ ] **Step 1: Inject `WKUserScript`** at document-start that wraps `console.log/warn/error/info/debug` into `window.__nustoConsole` ring buffer.

- [ ] **Step 2: Implement `browser_console_logs(since:)`** — drains via `evaluateJavaScript("JSON.stringify(window.__nustoConsole.filter(e => e.ts > \(since)))")`.

- [ ] **Step 3: Commit**

```
feat(mcp): inject console buffer + browser_console_logs verb
```

### Task 28: Env injection into terminal PTYs

**Files:**
- Modify: `Sources/Terminal/GhosttyTerminalView.swift` (or wherever shell env is composed)
- Modify: `Sources/App/AppModel.swift`

- [ ] **Step 1: Pass `NUSTO_BROWSER_SOCKET=<path>` and `NUSTO_TERMINAL_ID=<UUID>` and `NUSTO_AGENT_SESSION_ID=<UUID>`** when spawning a new terminal session. Find existing env composition and extend.

- [ ] **Step 2: Update `NUSTO_AGENT_SESSION_ID` dynamically** when an AI session is detected (hook into `PaneAIRegistry`'s detection) — write to a side-channel file or use shell update mechanism.

For v1, simplest: write `NUSTO_AGENT_SESSION_ID` per-pane to a file `~/.../nusto/<pid>/session-<paneid>` and have `nusto-mcp` read it. Avoids needing to mutate live env.

- [ ] **Step 3: Commit**

```
feat(terminal): inject NUSTO_BROWSER_SOCKET/TERMINAL_ID env into shells
```

### Task 29: Wire socket server lifecycle into `AppModel`

**Files:**
- Modify: `Sources/App/AppModel.swift`

- [ ] **Step 1: Start socket server when app launches; stop when terminating** (NSApp `applicationWillTerminate`).

- [ ] **Step 2: Construct `BrowserVerbDispatcher` with references to registries; wire to socket server**

- [ ] **Step 3: Commit**

```
feat(app): start / stop browser socket server with app lifecycle
```

---

## Phase 7 · `nusto-mcp` binary

### Task 30: `Tools/nusto-mcp/Package.swift`

**Files:**
- Create: `Tools/nusto-mcp/Package.swift`
- Create: `Tools/nusto-mcp/Sources/nusto-mcp/main.swift`
- Modify: `project.yml` to bundle the binary into the app

- [ ] **Step 1: Define a Swift Package executable target**

```swift
// Tools/nusto-mcp/Package.swift
// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "nusto-mcp",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "nusto-mcp", path: "Sources/nusto-mcp"),
    ]
)
```

- [ ] **Step 2: `main.swift` skeleton**

```swift
import Foundation

let socketPath = ProcessInfo.processInfo.environment["NUSTO_BROWSER_SOCKET"]
let sessionId = ProcessInfo.processInfo.environment["NUSTO_AGENT_SESSION_ID"]
let terminalId = ProcessInfo.processInfo.environment["NUSTO_TERMINAL_ID"]

guard let socketPath else {
    FileHandle.standardError.write("nusto-mcp: NUSTO_BROWSER_SOCKET not set\n".data(using: .utf8)!)
    exit(1)
}

// 1. Connect to nusto's Unix socket
// 2. Read MCP requests from stdin (line-delimited JSON-RPC over stdio)
// 3. Translate: MCP tool call → JSON-RPC over socket → parse response → MCP response on stdout
// 4. Implement MCP handshake (initialize, tools/list, tools/call)
```

- [ ] **Step 3: Commit**

```
feat(mcp): nusto-mcp swift package skeleton
```

### Task 31: MCP stdio handshake

**Files:**
- Modify: `Tools/nusto-mcp/Sources/nusto-mcp/main.swift`

- [ ] **Step 1: Implement MCP `initialize` method response** — return server capabilities (`tools` enabled).

- [ ] **Step 2: Implement `tools/list`** — return all 13 verbs as MCP tool descriptors.

- [ ] **Step 3: Implement `tools/call`** — translate to JSON-RPC over the Unix socket, return result.

Keep it minimal — MCP basics for tools work. Use stdio line-delimited.

- [ ] **Step 4: Commit**

```
feat(mcp): nusto-mcp stdio MCP server with 13 browser tools
```

### Task 32: Bundle `nusto-mcp` into the app

**Files:**
- Modify: `project.yml`
- Add a build phase that runs `swift build -c release` in `Tools/nusto-mcp/` and copies the binary into `nusto.app/Contents/Resources/nusto-mcp`.

- [ ] **Step 1: Add `preBuildScripts` entry**

```yaml
    preBuildScripts:
      - name: Build nusto-mcp
        script: |
          cd "$SRCROOT/Tools/nusto-mcp"
          swift build -c release --product nusto-mcp
          mkdir -p "$BUILT_PRODUCTS_DIR/$EXECUTABLE_FOLDER_PATH/../Resources"
          cp .build/release/nusto-mcp "$BUILT_PRODUCTS_DIR/$EXECUTABLE_FOLDER_PATH/../Resources/"
```

- [ ] **Step 2: Verify** the binary exists in `nusto.app/Contents/Resources/nusto-mcp` after a build.

- [ ] **Step 3: Commit**

```
chore(build): bundle nusto-mcp binary into app Resources/
```

### Task 33: Settings page "Copy MCP config snippet"

**Files:**
- Modify: `Sources/Settings/UI/SettingsRoot.swift` (or appropriate settings file)

- [ ] **Step 1: Add Browser settings tab** with explanation + a button "Copy MCP config snippet" that puts JSON like:

```json
{ "mcpServers": { "nusto": { "command": "/Applications/nusto.app/Contents/Resources/nusto-mcp" } } }
```

into the clipboard.

- [ ] **Step 2: Commit**

```
feat(settings): browser tab with MCP config snippet copy button
```

---

## Phase 8 · Smoke + polish

### Task 34: End-to-end smoke

- [ ] **Step 1: Manual smoke checklist:**
  - ⌘B opens browser pane
  - Type URL in popover, page loads
  - Back/forward/reload work
  - Right-click → Inspect Element opens Safari Web Inspector
  - With agent terminal active, run a test MCP call (`echo '{...tools/call...}' | nusto-mcp`) — should navigate the bonded browser
  - Two terminals (claude, codex) → each gets its own browser → swatch colors differ
  - Right-click swatch on free browser → "Hand to claude" → swatch turns sage
  - Close terminal → bonded browser closes (with confirm if non-blank)
  - Restart app → browser pane comes back with last URL

- [ ] **Step 2: Fix anything broken**

- [ ] **Step 3: Commit any fixes:** `chore(browser): smoke fixes`

### Task 35: Self-review & cleanup

- [ ] **Step 1: Run all tests:** `xcodebuild -scheme nusto test`
- [ ] **Step 2: Verify lint / strict-concurrency clean** (build with no warnings)
- [ ] **Step 3: Commit any final cleanup**

---

## File structure summary

### New files
```
Sources/Browser/
    BrowserPane.swift                      // T2, T17, T18, T27
    BrowserRegistry.swift                  // T3
    SessionHue.swift                       // T10
    OwnerSwatch.swift                      // T11
    BrowserContextMenu.swift               // T13
    BrowserChrome/
        BrowserFooterBar.swift             // T6, T9, T11, T13
        NavigationButtons.swift            // T7
        URLRow.swift                       // T7
        URLEditPopover.swift               // T8

Sources/MCP/
    JSONRPC.swift                          // T23
    BrowserSocketServer.swift              // T23
    BrowserVerbs.swift                     // T24, T25, T26, T27
    AccessibilitySnapshot.swift            // T26
    ConsoleBuffer.swift                    // T27

Tools/nusto-mcp/
    Package.swift                          // T30
    Sources/nusto-mcp/main.swift           // T30, T31

Tests/PaneTests/
    PaneBrowserStateTests.swift            // T1
    BrowserRegistryTests.swift             // T3

Tests/AestheticTests/
    SessionHueTests.swift                  // T10

Tests/AppTests/
    JSONRPCTests.swift                     // T23
    BrowserVerbsDispatchTests.swift        // T24

Tests/WorkspaceTests/
    WorkspacePersistenceBrowserTests.swift // T21

Tests/SidebarTests/
    PaneAIRegistrySessionIdTests.swift     // T14
```

### Modified files
```
Sources/Pane/Pane.swift                    // T1
Sources/Pane/PaneTreeView.swift            // T4, T12
Sources/Aesthetic/Palette.swift            // T10
Sources/Sidebar/PaneAIRegistry.swift       // T14
Sources/Sidebar/WorkspaceTabRow.swift      // T16
Sources/Workspace/WorkspaceController.swift // T13, T15, T19
Sources/Workspace/WorkspacePersistence.swift // T21
Sources/Shortcuts/ShortcutHandler.swift    // T15, T20
Sources/Terminal/GhosttyTerminalView.swift // T28
Sources/App/AppModel.swift                 // T22, T29
Sources/Settings/UI/SettingsRoot.swift     // T33
project.yml                                // T2, T32
```

---

## Self-review notes

- **Spec coverage:** All 13 verbs covered (T25, T26, T27); all UI elements (footer, nav, URL bar, swatch, popover, DevTools); ownership model + transfers; lifecycle; persistence; MCP wiring + binary; license noted in spec, no code-level implication.
- **Phasing:** Each phase ends with working software (Phase 1 = renders, Phase 2 = navigable, Phase 3 = ownership visible, Phase 4 = full UX, Phase 5 = persistent, Phase 6 = scriptable, Phase 7 = agent-callable, Phase 8 = smoked).
- **Type consistency:** `Pane.BrowserState`, `Pane.BrowserState.Owner`, `BrowserRegistry`, `BrowserVerbDispatcher` are referenced consistently across tasks.
- **Known fudges noted inline:**
  - Task 14: per-pane session ID falls back to `paneId` if registry doesn't expose a session ID — acceptable v1.
  - Task 20: programmatic ⌥⌘I toggle uses private API; v1 ships `isInspectable=true` + right-click only. Toast shortcut hint accepted.
  - Task 23: `NWListener` Unix socket support is macOS 14+; for macOS 13 we shim with BSD sockets. Implementation chooses path at runtime.
  - Task 28: dynamic env update uses sidecar files instead of mutating live PTY env.

These fudges are conscious v1 simplifications, not placeholder gaps.
