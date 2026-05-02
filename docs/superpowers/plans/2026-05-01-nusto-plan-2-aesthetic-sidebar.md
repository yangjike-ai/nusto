# nusto Plan 2 · Aesthetic Engine + Sidebar Implementation

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Apply the locked sci-fi-restrained visual system across nusto. Replace Plan 1's bare-bones UI with: Tokyo Night palette + cyber-cyan accents, JetBrains/SF Mono typography, HUD corner brackets, letterform tags, pulse-free pane focus dim, Zen-style hover-expand workspace sidebar with rename + alert dots, and Settings → Appearance with window opacity + blur sliders.

**Architecture:** Introduce a `Sources/Aesthetic/` package that exposes reusable view modifiers (`.letterformTag`, `.corners`, `.scanLines`) and SwiftUI primitives. The sidebar lives at `Sources/Sidebar/` with a Combine-driven hover state machine that animates between collapsed (60px) and expanded (240px) widths. Settings UI lives at `Sources/Settings/UI/`. NSVisualEffectView powers the background blur via a `BackgroundController` bridged into SwiftUI.

**Tech Stack:** SwiftUI, AppKit (for NSVisualEffectView, NSWindow chrome), Combine, Spring physics via SwiftUI animation curves.

**Depends on:** Plan 1 complete.

---

## File Structure

```
Sources/
  Aesthetic/
    Palette.swift                       # Color constants
    Typography.swift                    # Font definitions
    Modifiers/
      LetterformTag.swift               # CTX, CACHE, CLAUDE, etc.
      CornerBrackets.swift              # HUD corner decoration
      ScanLines.swift                   # subtle horizontal stripe overlay
      FocusDim.swift                    # saturate(0.35) + opacity(0.5) for unfocused
      AlertDot.swift                    # static red 6px dot
      PulseDiode.swift                  # ONLY for cursor (step blink)
    AnimationStyle.swift                # Reusable Spring + ease curves
  Sidebar/
    SidebarShell.swift                  # 60 ↔ 240px shell
    SidebarController.swift             # Hover state, pin persistence
    PinButton.swift                     # Option A SVG icon
    WorkspaceTabRow.swift               # Single tab card
    SidebarSection.swift                # SPACES / QUICK section header
    NewSpaceButton.swift                # + NEW SPACE row
    TabRenameField.swift                # Inline edit input
  Window/
    BackgroundController.swift          # NSVisualEffectView bridge
    BackgroundView.swift                # SwiftUI wrapper
    MainWindowController.swift          # (modified to use BackgroundView)
  Settings/
    UI/
      SettingsRoot.swift                # NSHostingController for Settings scene
      AppearancePane.swift              # Window Opacity + Blur sliders
      GeneralPane.swift                 # Reduce Motion + theme picker (single theme v1)
Tests/
  AestheticTests/
    PaletteTests.swift
    LetterformTagTests.swift
  SidebarTests/
    SidebarControllerTests.swift
    WorkspaceTabRenameTests.swift
  SettingsTests/
    AppearanceBindingTests.swift
```

---

### Task 1: Palette + Typography

**Files:**
- Create: `Sources/Aesthetic/Palette.swift`
- Create: `Sources/Aesthetic/Typography.swift`
- Create: `Tests/AestheticTests/PaletteTests.swift`

- [ ] **Step 1: Write failing palette test**

Create `Tests/AestheticTests/PaletteTests.swift`:

```swift
import XCTest
import SwiftUI
@testable import nusto

final class PaletteTests: XCTestCase {
    func testPalette_hasAllRequiredColors() {
        XCTAssertNotNil(Palette.background)
        XCTAssertNotNil(Palette.surface)
        XCTAssertNotNil(Palette.foreground)
        XCTAssertNotNil(Palette.subtleText)
        XCTAssertNotNil(Palette.cyan)
        XCTAssertNotNil(Palette.alertRed)
        XCTAssertNotNil(Palette.success)
        XCTAssertNotNil(Palette.warning)
        XCTAssertNotNil(Palette.purpleClaude)
        XCTAssertNotNil(Palette.blueCodex)
    }

    func testPalette_cyanMatchesSpecHex() {
        // Spec §5.1.1: #7dcfff
        let cyan = Palette.cyan
        let nsColor = NSColor(cyan)
        // Allow for color space conversion fuzz; check approximate components
        let inSrgb = nsColor.usingColorSpace(.sRGB)!
        XCTAssertEqual(inSrgb.redComponent, 0x7d / 255.0, accuracy: 0.01)
        XCTAssertEqual(inSrgb.greenComponent, 0xcf / 255.0, accuracy: 0.01)
        XCTAssertEqual(inSrgb.blueComponent, 0xff / 255.0, accuracy: 0.01)
    }
}
```

- [ ] **Step 2: Run, expect fail**

- [ ] **Step 3: Implement Palette**

Create `Sources/Aesthetic/Palette.swift`:

```swift
import SwiftUI

/// Locked palette per spec §5.1.1.
enum Palette {
    // Backgrounds (grays)
    static let background    = Color(hex: 0x0a0a0f)
    static let surface       = Color(hex: 0x15151b)
    static let surfaceLow    = Color(hex: 0x14141c)

    // Text (gradient of muted whites)
    static let foreground    = Color(hex: 0xc0caf5)
    static let subtleText    = Color(hex: 0x565f89)
    static let mutedText     = Color(hex: 0x414868)
    static let dimText       = Color(hex: 0x2f3340)

    // Accents (used sparingly per spec restraint principle)
    static let cyan          = Color(hex: 0x7dcfff)  // focus, active state
    static let alertRed      = Color(hex: 0xf7768e)  // attention only
    static let success       = Color(hex: 0x9ece6a)
    static let warning       = Color(hex: 0xe0af68)
    static let purpleClaude  = Color(hex: 0xbb9af7)
    static let blueCodex     = Color(hex: 0x7aa2f7)

    // Computed:
    static func surface(opacity: Double) -> Color {
        surface.opacity(opacity)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red:   Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >>  8) & 0xFF) / 255.0,
            blue:  Double( hex        & 0xFF) / 255.0,
            opacity: 1.0
        )
    }
}
```

- [ ] **Step 4: Run, expect pass**

- [ ] **Step 5: Implement Typography**

Create `Sources/Aesthetic/Typography.swift`:

```swift
import SwiftUI

/// Locked typography per spec §5.1.2.
enum Typography {
    // Use JetBrains Mono if available; fall back to SF Mono.
    private static let monoName = "JetBrains Mono"

    static func mono(size: CGFloat, weight: Font.Weight = .medium) -> Font {
        if let _ = NSFont(name: monoName, size: size) {
            return .custom(monoName, size: size).weight(weight)
        }
        return .system(size: size, weight: weight, design: .monospaced)
    }

    /// Body text (12pt, weight 500)
    static let body = mono(size: 12, weight: .medium)

    /// Section labels (10pt uppercase, weight 700)
    static let sectionLabel = mono(size: 10, weight: .bold)

    /// Letterform tags (8-9pt uppercase, weight 700)
    static let tag = mono(size: 9, weight: .bold)

    /// Tab titles (12pt weight 500)
    static let tabTitle = mono(size: 12, weight: .medium)

    /// Drawer values
    static let drawerValue = mono(size: 10, weight: .bold)
}

/// Letter spacing per spec §5.1.2 — apply via `.tracking()`.
enum LetterSpacing {
    static let body: CGFloat = 0.3
    static let sectionLabel: CGFloat = 1.5
    static let tag: CGFloat = 0.5
    static let bigLabel: CGFloat = 2.0
}
```

- [ ] **Step 6: Commit**

```bash
git add Sources/Aesthetic/Palette.swift Sources/Aesthetic/Typography.swift Tests/AestheticTests/
git commit -m "feat(aesthetic): Palette + Typography per spec §5.1"
```

---

### Task 2: LetterformTag view

**Files:**
- Create: `Sources/Aesthetic/Modifiers/LetterformTag.swift`
- Create: `Tests/AestheticTests/LetterformTagTests.swift`

- [ ] **Step 1: Write failing test**

Create `Tests/AestheticTests/LetterformTagTests.swift`:

```swift
import XCTest
import SwiftUI
@testable import nusto

final class LetterformTagTests: XCTestCase {
    func testTag_rendersText() {
        let tag = LetterformTag("CTX", color: .cyan)
        // SwiftUI views are tested via behavior; assert that the type compiles
        // and the public API holds. View snapshots come later.
        XCTAssertEqual(tag.text, "CTX")
        XCTAssertEqual(tag.color, .cyan)
    }

    func testTag_capitalizesAndSpacesAutomatically() {
        let tag = LetterformTag("ctx", color: .cyan)
        XCTAssertEqual(tag.normalizedText, "CTX")
    }
}
```

- [ ] **Step 2: Run, expect fail**

- [ ] **Step 3: Implement LetterformTag**

Create `Sources/Aesthetic/Modifiers/LetterformTag.swift`:

```swift
import SwiftUI

/// Locked v1 final muted styling: colored TEXT only — no chip border, no background.
/// Chips with a subtle background ARE used inside dense lists (Plan 4 inventory rows).
struct LetterformTag: View {
    let text: String
    let color: Color
    let style: Style

    enum Style { case plain, chip }

    init(_ text: String, color: Color, style: Style = .plain) {
        self.text = text
        self.color = color
        self.style = style
    }

    var normalizedText: String { text.uppercased() }

    var body: some View {
        switch style {
        case .plain:
            Text(normalizedText)
                .font(Typography.tag)
                .foregroundColor(color)
                .tracking(LetterSpacing.tag)

        case .chip:
            Text(normalizedText)
                .font(Typography.tag)
                .foregroundColor(color)
                .tracking(LetterSpacing.tag)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color.opacity(0.10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(color.opacity(0.30), lineWidth: 1)
                        )
                )
        }
    }
}

// Convenience constructors for canonical tags
extension LetterformTag {
    static func claude(style: Style = .plain) -> LetterformTag { .init("CLAUDE", color: Palette.purpleClaude, style: style) }
    static func codex(style: Style = .plain)  -> LetterformTag { .init("CODEX", color: Palette.blueCodex, style: style) }
    static func shell()  -> LetterformTag { .init("SHELL", color: Palette.subtleText) }
    static func web()    -> LetterformTag { .init("WEB", color: Palette.purpleClaude.opacity(0.7)) }
    static func ctx(style: Style = .plain) -> LetterformTag { .init("CTX", color: Palette.cyan, style: style) }
    static func cache(style: Style = .plain) -> LetterformTag { .init("CACHE", color: Palette.success, style: style) }
    static func mem() -> LetterformTag { .init("MEM", color: Palette.purpleClaude) }
}
```

- [ ] **Step 4: Run, expect pass**

- [ ] **Step 5: Commit**

```bash
git add Sources/Aesthetic/Modifiers/LetterformTag.swift Tests/AestheticTests/LetterformTagTests.swift
git commit -m "feat(aesthetic): LetterformTag with plain + chip styles"
```

---

### Task 3: AlertDot, FocusDim, CornerBrackets, ScanLines

**Files:**
- Create: `Sources/Aesthetic/Modifiers/AlertDot.swift`
- Create: `Sources/Aesthetic/Modifiers/FocusDim.swift`
- Create: `Sources/Aesthetic/Modifiers/CornerBrackets.swift`
- Create: `Sources/Aesthetic/Modifiers/ScanLines.swift`

- [ ] **Step 1: Implement AlertDot**

Create `Sources/Aesthetic/Modifiers/AlertDot.swift`:

```swift
import SwiftUI

/// Static red dot per spec §5.1.5 — NO pulse animation.
struct AlertDot: View {
    let size: CGFloat

    init(size: CGFloat = 6) {
        self.size = size
    }

    var body: some View {
        Circle()
            .fill(Palette.alertRed)
            .frame(width: size, height: size)
    }
}
```

- [ ] **Step 2: Implement FocusDim modifier**

Create `Sources/Aesthetic/Modifiers/FocusDim.swift`:

```swift
import SwiftUI

/// Apply to non-focused panes per spec §5.1.6.
struct FocusDimModifier: ViewModifier {
    let isFocused: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .saturation(isFocused ? 1.0 : 0.35)
            .opacity(isFocused ? 1.0 : 0.5)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isFocused)
    }
}

extension View {
    func focusDim(isFocused: Bool, reduceMotion: Bool = false) -> some View {
        modifier(FocusDimModifier(isFocused: isFocused, reduceMotion: reduceMotion))
    }
}
```

- [ ] **Step 3: Implement CornerBrackets**

Create `Sources/Aesthetic/Modifiers/CornerBrackets.swift`:

```swift
import SwiftUI

/// HUD-style corner brackets in top-left + top-right per spec §5.1.3.
/// Use only on outermost containers (window, not every pane).
struct CornerBrackets: ViewModifier {
    let color: Color
    let length: CGFloat
    let lineWidth: CGFloat

    init(color: Color = Palette.cyan.opacity(0.30),
         length: CGFloat = 12,
         lineWidth: CGFloat = 1) {
        self.color = color
        self.length = length
        self.lineWidth = lineWidth
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .topLeading) {
            Path { p in
                p.move(to: CGPoint(x: 0, y: length))
                p.addLine(to: .zero)
                p.addLine(to: CGPoint(x: length, y: 0))
            }
            .stroke(color, lineWidth: lineWidth)
            .frame(width: length, height: length)
        }
        .overlay(alignment: .topTrailing) {
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0))
                p.addLine(to: CGPoint(x: length, y: 0))
                p.addLine(to: CGPoint(x: length, y: length))
            }
            .stroke(color, lineWidth: lineWidth)
            .frame(width: length, height: length)
        }
    }
}

extension View {
    func cornerBrackets(color: Color = Palette.cyan.opacity(0.30)) -> some View {
        modifier(CornerBrackets(color: color))
    }
}
```

- [ ] **Step 4: Implement ScanLines**

Create `Sources/Aesthetic/Modifiers/ScanLines.swift`:

```swift
import SwiftUI

/// Very subtle horizontal scan-line texture for backgrounds per spec §5.1.3.
struct ScanLinesBackground: View {
    let opacity: Double

    init(opacity: Double = 0.014) {
        self.opacity = opacity
    }

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                let lineSpacing: CGFloat = 3
                var y: CGFloat = 0
                while y < size.height {
                    let rect = CGRect(x: 0, y: y, width: size.width, height: 1)
                    ctx.fill(Path(rect), with: .color(Palette.cyan.opacity(opacity)))
                    y += lineSpacing
                }
            }
        }
    }
}

extension View {
    func scanLines(opacity: Double = 0.014) -> some View {
        background(ScanLinesBackground(opacity: opacity))
    }
}
```

- [ ] **Step 5: Build, verify no compile errors**

```bash
xcodebuild -scheme nusto build
```

- [ ] **Step 6: Commit**

```bash
git add Sources/Aesthetic/Modifiers/
git commit -m "feat(aesthetic): AlertDot + FocusDim + CornerBrackets + ScanLines primitives"
```

---

### Task 4: Apply FocusDim to PaneTreeView

**Files:**
- Modify: `Sources/Pane/PaneTreeView.swift`

- [ ] **Step 1: Read current PaneTreeView and find where panes render**

The leaf rendering needs to know if its pane is the focused one.

- [ ] **Step 2: Apply focusDim modifier**

Modify `Sources/Pane/PaneTreeView.swift`:

```swift
import SwiftUI

struct PaneTreeView: View {
    let root: PaneNode
    let focusedPaneId: UUID?
    let reduceMotion: Bool
    let onPaneFocus: (UUID) -> Void

    var body: some View {
        renderNode(root)
    }

    @ViewBuilder
    private func renderNode(_ node: PaneNode) -> some View {
        switch node {
        case .leaf(let pane):
            TerminalPane(pane: pane, process: .defaultShell)
                .focusDim(isFocused: pane.id == focusedPaneId, reduceMotion: reduceMotion)
                .overlay(
                    pane.id == focusedPaneId
                        ? RoundedRectangle(cornerRadius: 0)
                            .strokeBorder(Palette.cyan.opacity(0.55), lineWidth: 1)
                        : nil
                )
                .onTapGesture { onPaneFocus(pane.id) }

        case .split(.vertical, _, let l, let r):
            HStack(spacing: 1) {
                renderNode(l)
                Color.gray.opacity(0.04).frame(width: 1)
                renderNode(r)
            }

        case .split(.horizontal, _, let t, let b):
            VStack(spacing: 1) {
                renderNode(t)
                Color.gray.opacity(0.04).frame(height: 1)
                renderNode(b)
            }
        }
    }
}
```

Update the call site in `ContentView`:

```swift
PaneTreeView(
    root: workspace.paneTree.root,
    focusedPaneId: workspace.paneTree.focusedPaneId,
    reduceMotion: appModel.settings.appearance.reduceMotion,
    onPaneFocus: { id in
        // wire to mutator helper on WorkspaceController
    }
)
```

- [ ] **Step 3: Manual verify**

Run app. ⌘D to split. Click between panes. Verify the focused pane has full color + cyan border, and the other dims to ~50% opacity + low saturation.

- [ ] **Step 4: Commit**

```bash
git add Sources/Pane/PaneTreeView.swift Sources/App/ContentView.swift
git commit -m "feat(pane): apply focusDim + cyan inset border to focused pane"
```

---

### Task 5: BackgroundController + NSVisualEffectView bridge

**Files:**
- Create: `Sources/Window/BackgroundController.swift`
- Create: `Sources/Window/BackgroundView.swift`

- [ ] **Step 1: Implement BackgroundController**

Create `Sources/Window/BackgroundController.swift`:

```swift
import Foundation
import Combine

@MainActor
final class BackgroundController: ObservableObject {
    @Published var windowOpacity: Double = SettingsModel.defaults.appearance.windowOpacity
    @Published var blurRadius: Int = SettingsModel.defaults.appearance.backgroundBlur
    @Published var sidebarInherits: Bool = SettingsModel.defaults.appearance.sidebarInheritsBackground

    private var cancellables: Set<AnyCancellable> = []

    init(settings: SettingsModel) {
        applySettings(settings.appearance)
    }

    func applySettings(_ a: SettingsModel.Appearance) {
        windowOpacity = a.windowOpacity
        blurRadius = a.backgroundBlur
        sidebarInherits = a.sidebarInheritsBackground
    }

    /// Pulled by sidebar shell to honor sidebarInherits toggle.
    var sidebarOpacity: Double { sidebarInherits ? windowOpacity : 0.5 }
    var sidebarBlur: Int { sidebarInherits ? blurRadius : 14 }
}
```

- [ ] **Step 2: Implement BackgroundView (NSVisualEffectView wrapper)**

Create `Sources/Window/BackgroundView.swift`:

```swift
import SwiftUI
import AppKit

struct BackgroundView: NSViewRepresentable {
    let opacity: Double
    let blurRadius: Int

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        // NSVisualEffectView material gives us system blur by category.
        // For continuous blur tuning we layer a CIFilter; v1 we keep this simple.
        nsView.alphaValue = max(0, min(1, opacity))
        nsView.layer?.backgroundColor = NSColor.black.withAlphaComponent(1.0 - opacity).cgColor
        // CALayer compositing filters give us controllable blur radius
        if blurRadius > 0 {
            let filter = CIFilter(name: "CIGaussianBlur")
            filter?.setValue(Double(blurRadius), forKey: "inputRadius")
            nsView.layer?.backgroundFilters = filter.map { [$0] } ?? []
        } else {
            nsView.layer?.backgroundFilters = []
        }
    }
}
```

NOTE: NSVisualEffectView's `material` system gives us preset translucency tiers. The CIFilter layer is the spec-locked customizable blur radius. Test on Apple Silicon — Intel may behave differently.

- [ ] **Step 3: Wire into MainWindowController**

Modify `Sources/Window/MainWindowController.swift` (from Plan 1):

```swift
@MainActor
final class MainWindowController: NSWindowController {
    let id = UUID()
    private let appModel: AppModel
    private let bgController: BackgroundController

    init(appModel: AppModel) {
        self.appModel = appModel
        self.bgController = BackgroundController(settings: appModel.settings)

        let window = NSWindow(...)  // (existing config)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = NSHostingView(rootView:
            ZStack {
                BackgroundView(
                    opacity: appModel.settings.appearance.windowOpacity,
                    blurRadius: appModel.settings.appearance.backgroundBlur
                )
                ContentView()
                    .environmentObject(appModel)
                    .environmentObject(self.bgController)
            }
        )
        super.init(window: window)
    }
}
```

- [ ] **Step 4: Manual verify**

Run app. The window should show desktop wallpaper through it (default 78% opacity). Visual hint: Set a colorful desktop background and confirm hue bleeds through.

- [ ] **Step 5: Commit**

```bash
git add Sources/Window/BackgroundController.swift Sources/Window/BackgroundView.swift Sources/Window/MainWindowController.swift
git commit -m "feat(window): NSVisualEffectView background with opacity + blur"
```

---

### Task 6: SidebarController state machine

**Files:**
- Create: `Sources/Sidebar/SidebarController.swift`
- Create: `Tests/SidebarTests/SidebarControllerTests.swift`

- [ ] **Step 1: Write failing tests**

Create `Tests/SidebarTests/SidebarControllerTests.swift`:

```swift
import XCTest
import Combine
@testable import nusto

@MainActor
final class SidebarControllerTests: XCTestCase {
    func testInitialState_collapsedAndUnpinned() {
        let ctrl = SidebarController()
        XCTAssertEqual(ctrl.state, .collapsed)
        XCTAssertFalse(ctrl.isPinned)
    }

    func testHover_expandsAfterDelay() async {
        let ctrl = SidebarController(hoverDelay: .milliseconds(10))
        ctrl.hoverEntered()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(ctrl.state, .expanded)
    }

    func testHoverExit_collapsesUnpinned() async {
        let ctrl = SidebarController(hoverDelay: .milliseconds(10))
        ctrl.hoverEntered()
        try? await Task.sleep(nanoseconds: 50_000_000)
        ctrl.hoverExited()
        XCTAssertEqual(ctrl.state, .collapsed)
    }

    func testHoverExit_doesNotCollapse_whenPinned() async {
        let ctrl = SidebarController(hoverDelay: .milliseconds(10))
        ctrl.togglePin()  // pinned == true
        XCTAssertEqual(ctrl.state, .expanded)
        ctrl.hoverEntered()
        ctrl.hoverExited()
        XCTAssertEqual(ctrl.state, .expanded)
    }

    func testTogglePin_persists() {
        let ctrl1 = SidebarController()
        ctrl1.togglePin()
        XCTAssertTrue(ctrl1.isPinned)

        // Simulate fresh controller reading persisted value
        let ctrl2 = SidebarController()
        XCTAssertTrue(ctrl2.isPinned)
        ctrl2.togglePin()  // cleanup for next test run
    }

    func testCollapsedWidth_is60() {
        let ctrl = SidebarController()
        XCTAssertEqual(ctrl.targetWidth, 60)
    }

    func testExpandedWidth_is240() {
        let ctrl = SidebarController()
        ctrl.togglePin()
        XCTAssertEqual(ctrl.targetWidth, 240)
        ctrl.togglePin()  // cleanup
    }
}
```

- [ ] **Step 2: Run, expect fail**

- [ ] **Step 3: Implement SidebarController**

Create `Sources/Sidebar/SidebarController.swift`:

```swift
import Foundation
import Combine

@MainActor
final class SidebarController: ObservableObject {
    enum State: Equatable {
        case collapsed
        case expanded
    }

    static let collapsedWidth: CGFloat = 60
    static let expandedWidth: CGFloat = 240
    static let pinPersistKey = "nusto.sidebar.isPinned"

    @Published private(set) var state: State = .collapsed
    @Published private(set) var isPinned: Bool

    private let hoverDelay: Duration
    private var hoverTask: Task<Void, Never>?

    init(hoverDelay: Duration = .milliseconds(200)) {
        self.hoverDelay = hoverDelay
        let pinned = UserDefaults.standard.bool(forKey: Self.pinPersistKey)
        self.isPinned = pinned
        self.state = pinned ? .expanded : .collapsed
    }

    var targetWidth: CGFloat {
        state == .expanded ? Self.expandedWidth : Self.collapsedWidth
    }

    func hoverEntered() {
        guard !isPinned else { return }
        hoverTask?.cancel()
        hoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.hoverDelay ?? .milliseconds(200))
            if Task.isCancelled { return }
            self?.state = .expanded
        }
    }

    func hoverExited() {
        guard !isPinned else { return }
        hoverTask?.cancel()
        state = .collapsed
    }

    func togglePin() {
        isPinned.toggle()
        UserDefaults.standard.set(isPinned, forKey: Self.pinPersistKey)
        state = isPinned ? .expanded : .collapsed
    }
}
```

- [ ] **Step 4: Run, expect pass**

- [ ] **Step 5: Commit**

```bash
git add Sources/Sidebar/SidebarController.swift Tests/SidebarTests/SidebarControllerTests.swift
git commit -m "feat(sidebar): SidebarController with hover-expand + persistent pin"
```

---

### Task 7: Pin button (Option A SVG)

**Files:**
- Create: `Sources/Sidebar/PinButton.swift`

- [ ] **Step 1: Implement PinButton**

Create `Sources/Sidebar/PinButton.swift`:

```swift
import SwiftUI

struct PinButton: View {
    let isPinned: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 3)
                    .fill(isPinned ? Palette.cyan.opacity(0.12) : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(
                                isPinned ? Palette.cyan.opacity(0.40) : Color.white.opacity(0.06),
                                lineWidth: 1
                            )
                    )
                pinIcon
                    .frame(width: 13, height: 13)
                    .foregroundColor(isPinned ? Palette.cyan : Palette.subtleText)
            }
            .frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .help(isPinned ? "Unpin sidebar (⌘B)" : "Pin sidebar (⌘B)")
    }

    /// Option A · SIDEBAR SLOT — SVG path translated to SwiftUI Path.
    private var pinIcon: some View {
        Canvas { ctx, size in
            let scale = size.width / 16.0

            // Outer rectangle outline
            let outer = CGRect(
                x: 2.5 * scale, y: 3 * scale,
                width: 11 * scale, height: 10 * scale
            )
            let outerRect = Path(roundedRect: outer, cornerSize: CGSize(width: 0.5 * scale, height: 0.5 * scale))
            ctx.stroke(outerRect, with: .color(.primary), lineWidth: 1.4)

            if isPinned {
                // Inner left bar (filled)
                let inner = CGRect(
                    x: 2.5 * scale, y: 3 * scale,
                    width: 3.5 * scale, height: 10 * scale
                )
                ctx.fill(Path(inner), with: .color(.primary))
            } else {
                // Inner divider line
                var path = Path()
                path.move(to: CGPoint(x: 6 * scale, y: 3 * scale))
                path.addLine(to: CGPoint(x: 6 * scale, y: 13 * scale))
                ctx.stroke(path, with: .color(.primary), lineWidth: 1.4)
            }
        }
    }
}
```

- [ ] **Step 2: Build + manual verify by adding a temp preview**

In Xcode SwiftUI Preview:

```swift
#Preview {
    HStack(spacing: 20) {
        PinButton(isPinned: false, action: {})
        PinButton(isPinned: true, action: {})
    }
    .padding()
    .background(Palette.background)
}
```

Verify the icons match spec mockup (Option A · SIDEBAR SLOT).

- [ ] **Step 3: Commit**

```bash
git add Sources/Sidebar/PinButton.swift
git commit -m "feat(sidebar): PinButton with Option A · SIDEBAR SLOT SVG"
```

---

### Task 8: WorkspaceTabRow with rename

**Files:**
- Create: `Sources/Sidebar/WorkspaceTabRow.swift`
- Create: `Sources/Sidebar/TabRenameField.swift`
- Create: `Tests/SidebarTests/WorkspaceTabRenameTests.swift`

- [ ] **Step 1: Write failing rename test**

Create `Tests/SidebarTests/WorkspaceTabRenameTests.swift`:

```swift
import XCTest
import SwiftUI
@testable import nusto

@MainActor
final class WorkspaceTabRenameTests: XCTestCase {
    func testRenameViewModel_initializesWithCurrentName() {
        let vm = WorkspaceTabRenameVM(initialName: "old")
        XCTAssertEqual(vm.draft, "old")
        XCTAssertFalse(vm.isEditing)
    }

    func testStartEditing_selectsAllText() {
        let vm = WorkspaceTabRenameVM(initialName: "ml-research")
        vm.startEditing()
        XCTAssertTrue(vm.isEditing)
    }

    func testCommit_appliesValidName() throws {
        let vm = WorkspaceTabRenameVM(initialName: "old")
        vm.startEditing()
        vm.draft = "new"
        let result = vm.commit()
        XCTAssertEqual(result, "new")
        XCTAssertFalse(vm.isEditing)
    }

    func testCommit_rejectsEmptyName() {
        let vm = WorkspaceTabRenameVM(initialName: "ok")
        vm.startEditing()
        vm.draft = "   "
        XCTAssertNil(vm.commit(), "Empty name returns nil")
        XCTAssertEqual(vm.draft, "ok", "Draft reverted")
        XCTAssertFalse(vm.isEditing)
    }

    func testCommit_clampsToMaxLength() {
        let vm = WorkspaceTabRenameVM(initialName: "ok")
        vm.startEditing()
        vm.draft = String(repeating: "a", count: 50)
        XCTAssertNil(vm.commit())
    }

    func testCancel_revertsToOriginal() {
        let vm = WorkspaceTabRenameVM(initialName: "ok")
        vm.startEditing()
        vm.draft = "different"
        vm.cancel()
        XCTAssertEqual(vm.draft, "ok")
        XCTAssertFalse(vm.isEditing)
    }
}
```

- [ ] **Step 2: Run, expect fail**

- [ ] **Step 3: Implement TabRenameField + VM**

Create `Sources/Sidebar/TabRenameField.swift`:

```swift
import SwiftUI

@MainActor
final class WorkspaceTabRenameVM: ObservableObject {
    @Published var draft: String
    @Published var isEditing: Bool = false
    let originalName: String

    init(initialName: String) {
        self.originalName = initialName
        self.draft = initialName
    }

    func startEditing() {
        draft = originalName
        isEditing = true
    }

    /// Returns the new name if valid; nil otherwise (and reverts draft).
    @discardableResult
    func commit() -> String? {
        defer { isEditing = false }
        do {
            try Workspace.validateName(draft)
            return draft.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            draft = originalName
            return nil
        }
    }

    func cancel() {
        draft = originalName
        isEditing = false
    }
}

struct TabRenameField: View {
    @ObservedObject var vm: WorkspaceTabRenameVM
    let onCommit: (String) -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("", text: $vm.draft)
            .focused($isFocused)
            .textFieldStyle(.plain)
            .font(Typography.tabTitle)
            .foregroundColor(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.black.opacity(0.4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .strokeBorder(Palette.cyan.opacity(0.5), lineWidth: 1)
                    )
            )
            .onAppear { isFocused = true }
            .onSubmit {
                if let name = vm.commit() { onCommit(name) }
            }
            .onExitCommand { vm.cancel() }
    }
}
```

- [ ] **Step 4: Run rename tests, expect pass**

- [ ] **Step 5: Implement WorkspaceTabRow**

Create `Sources/Sidebar/WorkspaceTabRow.swift`:

```swift
import SwiftUI

struct WorkspaceTabRow: View {
    let workspace: Workspace
    let isActive: Bool
    let isIdle: Bool
    let hasAlert: Bool
    let onSelect: () -> Void
    let onRename: (String) -> Void

    @StateObject private var renameVM: WorkspaceTabRenameVM

    init(
        workspace: Workspace,
        isActive: Bool,
        isIdle: Bool,
        hasAlert: Bool,
        onSelect: @escaping () -> Void,
        onRename: @escaping (String) -> Void
    ) {
        self.workspace = workspace
        self.isActive = isActive
        self.isIdle = isIdle
        self.hasAlert = hasAlert
        self.onSelect = onSelect
        self.onRename = onRename
        _renameVM = StateObject(wrappedValue: WorkspaceTabRenameVM(initialName: workspace.name))
    }

    var body: some View {
        HStack(spacing: 8) {
            if renameVM.isEditing {
                TabRenameField(vm: renameVM, onCommit: { name in
                    onRename(name)
                })
            } else {
                Text(workspace.name)
                    .font(Typography.tabTitle)
                    .foregroundColor(titleColor)
                    .tracking(LetterSpacing.body)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
            if hasAlert { AlertDot() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 32)
        .background(rowBackground)
        .overlay(alignment: .leading) {
            if isActive {
                Rectangle()
                    .fill(Palette.cyan)
                    .frame(width: 2)
                    .padding(.vertical, 4)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { renameVM.startEditing() }
        .onTapGesture { onSelect() }
        .contextMenu {
            Button("Rename") { renameVM.startEditing() }
            Button("Archive") { /* Plan 2 v1 no-op */ }
            Divider()
            Button("Close", role: .destructive) { /* close hook */ }
        }
    }

    private var titleColor: Color {
        if isIdle { Palette.subtleText }
        else if isActive { .white }
        else { Palette.foreground }
    }

    @ViewBuilder
    private var rowBackground: some View {
        if isActive {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.white.opacity(0.04))
        } else {
            Color.clear
        }
    }
}
```

- [ ] **Step 6: Commit**

```bash
git add Sources/Sidebar/WorkspaceTabRow.swift Sources/Sidebar/TabRenameField.swift Tests/SidebarTests/WorkspaceTabRenameTests.swift
git commit -m "feat(sidebar): WorkspaceTabRow with double-click rename"
```

---

### Task 9: SidebarShell + sections + new-space button

**Files:**
- Create: `Sources/Sidebar/SidebarShell.swift`
- Create: `Sources/Sidebar/SidebarSection.swift`
- Create: `Sources/Sidebar/NewSpaceButton.swift`

- [ ] **Step 1: Implement SidebarSection**

Create `Sources/Sidebar/SidebarSection.swift`:

```swift
import SwiftUI

struct SidebarSection: View {
    let label: String
    let trailing: AnyView?

    init(_ label: String, trailing: (() -> some View)? = { EmptyView() as? Never }) {
        self.label = label
        self.trailing = trailing.map { AnyView($0()) }
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(label.uppercased())
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.subtleText)
                .tracking(LetterSpacing.sectionLabel)
            Rectangle()
                .fill(Color.white.opacity(0.04))
                .frame(height: 1)
            if let trailing { trailing }
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }
}
```

- [ ] **Step 2: Implement NewSpaceButton**

Create `Sources/Sidebar/NewSpaceButton.swift`:

```swift
import SwiftUI

struct NewSpaceButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("+ NEW SPACE")
                .font(Typography.body)
                .foregroundColor(Palette.mutedText)
                .tracking(LetterSpacing.body)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(Color.white.opacity(0.08), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                )
        }
        .buttonStyle(.plain)
    }
}
```

- [ ] **Step 3: Implement SidebarShell**

Create `Sources/Sidebar/SidebarShell.swift`:

```swift
import SwiftUI

struct SidebarShell: View {
    @ObservedObject var controller: SidebarController
    @ObservedObject var workspaces: WorkspaceController
    @EnvironmentObject var bgController: BackgroundController

    var body: some View {
        VStack(spacing: 0) {
            SidebarSection("SPACES") {
                PinButton(isPinned: controller.isPinned) {
                    controller.togglePin()
                }
            }

            VStack(spacing: 2) {
                ForEach(workspaces.workspaces) { ws in
                    WorkspaceTabRow(
                        workspace: ws,
                        isActive: ws.id == workspaces.activeId,
                        isIdle: false, // wire to actual idle detection in Plan 4/5
                        hasAlert: false, // wire when notifications land
                        onSelect: { workspaces.activate(id: ws.id) },
                        onRename: { newName in
                            try? workspaces.rename(id: ws.id, to: newName)
                        }
                    )
                }
                NewSpaceButton {
                    workspaces.create(name: "Workspace \(workspaces.workspaces.count + 1)")
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)

            Spacer()

            SidebarSection("QUICK")
            VStack(spacing: 2) {
                memoryAtlasRow
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 14)
        }
        .frame(width: controller.targetWidth, alignment: .leading)
        .background(
            ZStack {
                Color(red: 8/255, green: 8/255, blue: 12/255).opacity(bgController.sidebarOpacity * 0.65)
                if bgController.sidebarBlur > 0 {
                    BackgroundView(opacity: bgController.sidebarOpacity, blurRadius: bgController.sidebarBlur)
                }
            }
        )
        .overlay(alignment: .trailing) {
            // Right edge cyan vertical hint when pinned
            if controller.isPinned {
                Rectangle()
                    .fill(LinearGradient(
                        colors: [.clear, Palette.cyan.opacity(0.3), .clear],
                        startPoint: .top, endPoint: .bottom))
                    .frame(width: 1)
                    .blur(radius: 0.5)
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active: controller.hoverEntered()
            case .ended: controller.hoverExited()
            }
        }
        .animation(.spring(duration: 0.22), value: controller.targetWidth)
        .clipped()
    }

    private var memoryAtlasRow: some View {
        // Placeholder until Plan 5 adds full Atlas integration
        HStack(spacing: 8) {
            Text("Memory Atlas")
                .font(Typography.tabTitle)
                .foregroundColor(Palette.purpleClaude)
                .tracking(LetterSpacing.body)
            Spacer()
            Text("⌘⇧M")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.white.opacity(0.04))
                )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 32)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(Palette.purpleClaude.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(Palette.purpleClaude.opacity(0.25), lineWidth: 1)
                )
        )
    }
}
```

- [ ] **Step 4: Wire into ContentView**

Modify `Sources/App/ContentView.swift`:

```swift
struct ContentView: View {
    @EnvironmentObject var appModel: AppModel
    @StateObject private var sidebar = SidebarController()
    @EnvironmentObject var bgController: BackgroundController

    var body: some View {
        HStack(spacing: 0) {
            SidebarShell(
                controller: sidebar,
                workspaces: appModel.workspaces
            )
            if let workspace = appModel.workspaces.workspaces.first(where: { $0.id == appModel.workspaces.activeId }) {
                PaneTreeView(
                    root: workspace.paneTree.root,
                    focusedPaneId: workspace.paneTree.focusedPaneId,
                    reduceMotion: appModel.settings.appearance.reduceMotion,
                    onPaneFocus: { _ in /* wire later */ }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 800, minHeight: 500)
    }
}
```

- [ ] **Step 5: Wire ⌘B to togglePin**

Modify `Sources/Shortcuts/ShortcutHandler.swift`:

```swift
case .toggleSidebarPin:
    NotificationCenter.default.post(name: .nustoToggleSidebarPin, object: nil)
```

Add to top of file:

```swift
extension Notification.Name {
    static let nustoToggleSidebarPin = Notification.Name("nustoToggleSidebarPin")
}
```

In `SidebarShell`:

```swift
.onReceive(NotificationCenter.default.publisher(for: .nustoToggleSidebarPin)) { _ in
    controller.togglePin()
}
```

- [ ] **Step 6: Manual verify**

Run app. Verify:
- Sidebar shows collapsed at 60px
- Hover left edge → expands to 240px (with spring animation)
- Mouse leaves → collapses
- Click Pin button → stays expanded; pin icon switches to filled state
- ⌘B toggles pin
- Double-click a workspace title → enters rename mode; ⏎ saves; ESC cancels
- + NEW SPACE creates a new workspace

- [ ] **Step 7: Commit**

```bash
git add Sources/Sidebar/SidebarShell.swift Sources/Sidebar/SidebarSection.swift Sources/Sidebar/NewSpaceButton.swift Sources/App/ContentView.swift Sources/Shortcuts/ShortcutHandler.swift
git commit -m "feat(sidebar): full SidebarShell with hover-expand + sections + new space"
```

---

### Task 10: Settings → Appearance UI

**Files:**
- Create: `Sources/Settings/UI/SettingsRoot.swift`
- Create: `Sources/Settings/UI/AppearancePane.swift`
- Modify: `Sources/App/NustoApp.swift`

- [ ] **Step 1: Implement AppearancePane**

Create `Sources/Settings/UI/AppearancePane.swift`:

```swift
import SwiftUI

struct AppearancePane: View {
    @EnvironmentObject var appModel: AppModel
    @EnvironmentObject var bgController: BackgroundController

    var body: some View {
        Form {
            Section {
                opacityRow
                blurRow
                inheritsRow
            } header: {
                Text("Background")
                    .font(Typography.sectionLabel)
                    .foregroundColor(Palette.cyan)
                    .tracking(LetterSpacing.sectionLabel)
            }

            Section {
                reduceMotionRow
                themeRow
            } header: {
                Text("Theme")
                    .font(Typography.sectionLabel)
                    .foregroundColor(Palette.cyan)
                    .tracking(LetterSpacing.sectionLabel)
            }
        }
        .formStyle(.grouped)
        .background(Palette.background)
    }

    private var opacityRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Window Opacity")
                Spacer()
                Text("\(Int(appModel.settings.appearance.windowOpacity * 100))%")
                    .foregroundColor(Palette.cyan)
                    .font(Typography.body)
            }
            Slider(
                value: Binding(
                    get: { appModel.settings.appearance.windowOpacity },
                    set: {
                        appModel.settings.appearance.windowOpacity = $0
                        bgController.windowOpacity = $0
                        try? appModel.persist()
                    }),
                in: 0...1
            )
            Text("0% = fully transparent · 100% = solid")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
        }
    }

    private var blurRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Background Blur")
                Spacer()
                Text("\(appModel.settings.appearance.backgroundBlur) px")
                    .foregroundColor(Palette.cyan)
                    .font(Typography.body)
            }
            Slider(
                value: Binding(
                    get: { Double(appModel.settings.appearance.backgroundBlur) },
                    set: {
                        appModel.settings.appearance.backgroundBlur = Int($0)
                        bgController.blurRadius = Int($0)
                        try? appModel.persist()
                    }),
                in: 0...40, step: 1
            )
            Text("Gaussian blur applied to the desktop behind")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
        }
    }

    private var inheritsRow: some View {
        Toggle(isOn: Binding(
            get: { appModel.settings.appearance.sidebarInheritsBackground },
            set: {
                appModel.settings.appearance.sidebarInheritsBackground = $0
                bgController.sidebarInherits = $0
                try? appModel.persist()
            }
        )) {
            VStack(alignment: .leading) {
                Text("Sidebar Inherits Background")
                Text("Sidebar uses same opacity & blur as window")
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            }
        }
    }

    private var reduceMotionRow: some View {
        Toggle(isOn: Binding(
            get: { appModel.settings.appearance.reduceMotion },
            set: {
                appModel.settings.appearance.reduceMotion = $0
                try? appModel.persist()
            }
        )) {
            VStack(alignment: .leading) {
                Text("Reduce Motion")
                Text("Disable spring animations & cursor blink")
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            }
        }
    }

    private var themeRow: some View {
        Picker("Color Scheme", selection: .constant("Tokyo Night")) {
            Text("Tokyo Night").tag("Tokyo Night")
        }
        .disabled(true)
        .help("More themes coming in v2")
    }
}
```

- [ ] **Step 2: Implement SettingsRoot**

Create `Sources/Settings/UI/SettingsRoot.swift`:

```swift
import SwiftUI

struct SettingsRoot: View {
    var body: some View {
        TabView {
            AppearancePane()
                .tabItem { Label("Appearance", systemImage: "paintbrush") }
            // Plan 3-5 will add Quota / Memory / Context / Keyboard tabs
        }
        .frame(width: 640, height: 480)
    }
}
```

- [ ] **Step 3: Wire into NustoApp**

Modify `Sources/App/NustoApp.swift`:

```swift
@main
struct NustoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            SettingsRoot()
                .environmentObject(appDelegate.appModel)
                .environmentObject(appDelegate.bgController)
        }
    }
}
```

Add `bgController` to `AppDelegate`:

```swift
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appModel = AppModel()
    lazy var bgController = BackgroundController(settings: appModel.settings)
    // ...
}
```

Add a `persist()` helper on `AppModel`:

```swift
func persist() throws {
    try settingsStore.save(settings)
    try persistence.save(workspaces: workspaces.workspaces, activeId: workspaces.activeId)
}
```

- [ ] **Step 4: Manual verify**

Run app. Press ⌘, to open Settings. Verify:
- Appearance tab loads
- Sliding "Window Opacity" updates the live window translucency
- Sliding "Background Blur" updates blur (visible against colorful desktop wallpaper)
- Toggling "Sidebar Inherits" updates sidebar bg
- Toggling "Reduce Motion" disables sidebar spring animation on next pin toggle

- [ ] **Step 5: Commit**

```bash
git add Sources/Settings/UI/ Sources/App/AppModel.swift Sources/App/AppDelegate.swift Sources/App/NustoApp.swift
git commit -m "feat(settings): Appearance pane with opacity + blur sliders"
```

---

### Task 11: Apply ScanLines + Aesthetic to PaneTreeView

**Files:**
- Modify: `Sources/Pane/PaneTreeView.swift`

- [ ] **Step 1: Update pane titlebar to use letterform tags**

Modify pane rendering to add a small titlebar showing the pane kind via `LetterformTag`:

```swift
case .leaf(let pane):
    VStack(spacing: 0) {
        paneTitlebar(pane)
        TerminalPane(pane: pane, process: .defaultShell)
    }
    .focusDim(isFocused: pane.id == focusedPaneId, reduceMotion: reduceMotion)
    .overlay(
        pane.id == focusedPaneId
            ? RoundedRectangle(cornerRadius: 0)
                .strokeBorder(Palette.cyan.opacity(0.55), lineWidth: 1)
            : nil
    )
    .onTapGesture { onPaneFocus(pane.id) }
```

```swift
private func paneTitlebar(_ pane: Pane) -> some View {
    HStack(spacing: 8) {
        switch pane.kind {
        case .terminal: LetterformTag.shell()
        case .browser: LetterformTag.web()
        }
        Text(pane.title)
            .font(Typography.body)
            .foregroundColor(Palette.foreground)
        Spacer()
    }
    .padding(.horizontal, 10)
    .frame(height: 26)
    .background(Color.white.opacity(0.015))
    .overlay(
        Rectangle().fill(Color.white.opacity(0.04)).frame(height: 1),
        alignment: .bottom
    )
}
```

- [ ] **Step 2: Apply scan-line texture to window background**

In `MainWindowController` content view:

```swift
ZStack {
    BackgroundView(...)
    ScanLinesBackground(opacity: 0.014)
        .allowsHitTesting(false)
    ContentView()
        .environmentObject(appModel)
        .environmentObject(self.bgController)
}
```

- [ ] **Step 3: Apply CornerBrackets to outer window content**

```swift
ContentView()
    .cornerBrackets()
```

- [ ] **Step 4: Manual verify aesthetic**

Run app. Verify:
- Pane titlebars show muted SHELL / WEB letterform tags
- Subtle scan-line pattern visible across window background
- Top corners of window content show cyan HUD brackets
- Focused pane has cyan border, unfocused panes desaturated

Cross-check against the locked v1+dim mockup at `.superpowers/brainstorm/26766-1777688321/content/v1-with-dim-unfocus.html`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Pane/PaneTreeView.swift Sources/Window/MainWindowController.swift
git commit -m "feat(aesthetic): apply scan lines + corner brackets + pane titlebars"
```

---

## Plan 2 Self-Review

**Spec coverage check:**

| Spec section | Plan 2 task |
|---|---|
| §5.1.1 Color palette | Task 1 |
| §5.1.2 Typography | Task 1 |
| §5.1.3 HUD elements | Tasks 3, 11 |
| §5.1.4 Letterform tags | Tasks 2, 11 |
| §5.1.5 Indicators (static) | Task 3 (AlertDot) |
| §5.1.6 Pane focus dim | Task 4 |
| §5.1.7 Spring physics + Reduce Motion | Tasks 6, 10 |
| §5.2 Workspace Sidebar | Tasks 6-9 |
| §5.4 Background customization | Tasks 5, 10 |

**Out of scope:** Reduce Motion is plumbed but only affects sidebar spring + focus dim transitions in v1; full motion-reduction sweep happens in later plans as features land.

**Placeholder scan:** Idle/alert detection in `WorkspaceTabRow` is hard-coded `false` — explicitly noted as Plan 4/5 wiring point. Memory Atlas row in `SidebarShell.memoryAtlasRow` is a placeholder pending Plan 5; the row works but the click action is a no-op (will be wired in Plan 5 Task X).

**Type consistency check:** `Palette`, `Typography`, `LetterformTag`, `AlertDot`, `FocusDimModifier`, `CornerBrackets`, `ScanLinesBackground`, `SidebarController`, `PinButton`, `WorkspaceTabRow`, `WorkspaceTabRenameVM`, `TabRenameField`, `SidebarShell`, `BackgroundController`, `BackgroundView`, `AppearancePane`, `SettingsRoot` — checked across tasks.

**Risks:**
- NSVisualEffectView's CIFilter integration with `backgroundFilters` may behave inconsistently across macOS versions and graphics hardware. Provide a fallback in `BackgroundView.updateNSView` that gracefully degrades to material-based blur if filters aren't supported.
- `onContinuousHover` is iOS 16+/macOS 13+ — confirm minimum deployment target supports this. If not, fall back to `NSTrackingArea` via NSViewRepresentable.
- Spring animation in `SidebarShell` uses iOS 17+/macOS 14+ `.spring(duration:)` API. If targeting earlier, use `.spring(response:dampingFraction:)`.
