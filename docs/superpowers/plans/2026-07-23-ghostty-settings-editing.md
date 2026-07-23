# Ghostty Settings Editing Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Terminal settings edit Ghostty's actual configuration file, restore standard text-editing commands, add Clear and Reload, and make `Command-,` open Settings.

**Architecture:** Keep configuration resolution and persistence in `GhosttyConfigStore`, using Ghostty's own path preference semantics with injectable roots for tests. Replace the shared SwiftUI `TextEditor` with a focused AppKit bridge that owns key-equivalent dispatch. Route application-menu and shortcut Settings requests through one notification-backed SwiftUI `openSettings` bridge, retaining the macOS 13 selector fallback.

**Tech Stack:** Swift 5, SwiftUI, AppKit, XCTest, Xcode/xcodebuild

---

### Task 1: Resolve and persist the active Ghostty configuration

**Files:**
- Modify: `Sources/Settings/UI/TerminalSettingsPane.swift`
- Modify: `Tests/SettingsTests/SettingsRootTests.swift`

- [ ] **Step 1: Add failing resolver and persistence tests**

Add `Foundation` and the following cases to `SettingsRootTests`:

```swift
func testGhosttyConfigResolverPrefersFirstNonEmptyCandidate() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("nusto-ghostty-path-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let support = root.appendingPathComponent("support", isDirectory: true)
    let home = root.appendingPathComponent("home", isDirectory: true)
    let emptyPreferred = support.appendingPathComponent(
        "com.mitchellh.ghostty/config.ghostty"
    )
    let xdgLegacy = home.appendingPathComponent(".config/ghostty/config")
    try FileManager.default.createDirectory(
        at: emptyPreferred.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data().write(to: emptyPreferred)
    try FileManager.default.createDirectory(
        at: xdgLegacy.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data("font-size = 14".utf8).write(to: xdgLegacy)

    let resolved = GhosttyConfigStore.resolveFileURL(
        applicationSupportDirectory: support,
        homeDirectory: home,
        xdgConfigHome: nil
    )

    XCTAssertEqual(resolved.standardizedFileURL, xdgLegacy.standardizedFileURL)
}

func testGhosttyConfigResolverUsesPreferredMacPathWhenNoneExist() {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("nusto-ghostty-empty-\(UUID())", isDirectory: true)
    let support = root.appendingPathComponent("support", isDirectory: true)
    let home = root.appendingPathComponent("home", isDirectory: true)

    let resolved = GhosttyConfigStore.resolveFileURL(
        applicationSupportDirectory: support,
        homeDirectory: home,
        xdgConfigHome: nil
    )

    XCTAssertEqual(
        resolved.standardizedFileURL,
        support.appendingPathComponent(
            "com.mitchellh.ghostty/config.ghostty"
        ).standardizedFileURL
    )
}

func testGhosttyConfigResolverPrefersLegacyMacFileOverXDG() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("nusto-ghostty-legacy-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let support = root.appendingPathComponent("support", isDirectory: true)
    let home = root.appendingPathComponent("home", isDirectory: true)
    let legacyMac = support.appendingPathComponent(
        "com.mitchellh.ghostty/config"
    )
    let xdgPreferred = home.appendingPathComponent(
        ".config/ghostty/config.ghostty"
    )
    for file in [legacyMac, xdgPreferred] {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("font-size = 14".utf8).write(to: file)
    }

    let resolved = GhosttyConfigStore.resolveFileURL(
        applicationSupportDirectory: support,
        homeDirectory: home,
        xdgConfigHome: nil
    )

    XCTAssertEqual(resolved.standardizedFileURL, legacyMac.standardizedFileURL)
}

func testGhosttyConfigResolverHonorsXDGRootAndSkipsNonRegularCandidates() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("nusto-ghostty-xdg-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let support = root.appendingPathComponent("support", isDirectory: true)
    let home = root.appendingPathComponent("home", isDirectory: true)
    let preferredMac = support.appendingPathComponent(
        "com.mitchellh.ghostty/config.ghostty",
        isDirectory: true
    )
    try FileManager.default.createDirectory(
        at: preferredMac,
        withIntermediateDirectories: true
    )
    let customXDG = root.appendingPathComponent("custom-xdg", isDirectory: true)
    let xdgPreferred = customXDG.appendingPathComponent("ghostty/config.ghostty")
    try FileManager.default.createDirectory(
        at: xdgPreferred.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data("font-family = Mono".utf8).write(to: xdgPreferred)

    let resolved = GhosttyConfigStore.resolveFileURL(
        applicationSupportDirectory: support,
        homeDirectory: home,
        xdgConfigHome: customXDG.path
    )

    XCTAssertEqual(
        resolved.standardizedFileURL,
        xdgPreferred.standardizedFileURL
    )
}

func testGhosttyConfigStoreLoadsAndAtomicallySavesResolvedFile() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("nusto-ghostty-store-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("nested/config.ghostty")
    let store = GhosttyConfigStore(fileURL: file)

    XCTAssertEqual(try store.load(), GhosttyConfigStore.defaultsTemplate)

    try store.save("font-size = 15")

    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "font-size = 15")
    XCTAssertEqual(try store.load(), "font-size = 15")
}

func testGhosttyConfigStoreSurfacesUnreadableTextInsteadOfUsingTemplate() throws {
    let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("nusto-ghostty-invalid-\(UUID())")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data([0xFF, 0xFE, 0xFD]).write(to: file)

    XCTAssertThrowsError(try GhosttyConfigStore(fileURL: file).load())
}
```

- [ ] **Step 2: Run the tests and verify the new API is missing**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  -only-testing:nustoTests/SettingsRootTests test
```

Expected: FAIL because `resolveFileURL`, `init(fileURL:)`, and `load()` do not
exist.

- [ ] **Step 3: Implement the resolver and instance store**

Replace the static hard-coded storage portion of `GhosttyConfigStore` with:

```swift
struct GhosttyConfigStore {
    let fileURL: URL

    init(fileURL: URL = Self.resolveFileURL()) {
        self.fileURL = fileURL
    }

    static var defaultsTemplate: String {
        """
        # ghostty config — see https://ghostty.org/docs/config
        # Examples (uncomment to use):
        # font-family = "JetBrains Mono"
        # font-size = 13
        # theme = "Tokyo Night"
        # cursor-style = block
        # window-padding-x = 8
        # window-padding-y = 8
        """
    }

    static func resolveFileURL(
        applicationSupportDirectory: URL = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        xdgConfigHome: String? = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"],
        fileManager: FileManager = .default
    ) -> URL {
        let xdgRoot: URL
        if let xdgConfigHome, !xdgConfigHome.isEmpty {
            xdgRoot = URL(fileURLWithPath: xdgConfigHome, isDirectory: true)
        } else {
            xdgRoot = homeDirectory.appendingPathComponent(".config", isDirectory: true)
        }

        let candidates = [
            applicationSupportDirectory.appendingPathComponent(
                "com.mitchellh.ghostty/config.ghostty"
            ),
            applicationSupportDirectory.appendingPathComponent(
                "com.mitchellh.ghostty/config"
            ),
            xdgRoot.appendingPathComponent("ghostty/config.ghostty"),
            xdgRoot.appendingPathComponent("ghostty/config"),
        ]

        var firstExisting: URL?
        for candidate in candidates {
            guard let values = try? candidate.resourceValues(
                forKeys: [.isRegularFileKey, .fileSizeKey]
            ), values.isRegularFile == true else {
                continue
            }
            if firstExisting == nil { firstExisting = candidate }
            if (values.fileSize ?? 0) > 0 { return candidate }
        }
        return firstExisting ?? candidates[0]
    }

    func load(fileManager: FileManager = .default) throws -> String {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return Self.defaultsTemplate
        }
        return try String(contentsOf: fileURL, encoding: .utf8)
    }

    func save(_ text: String, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try text.write(to: fileURL, atomically: true, encoding: .utf8)
    }
}
```

- [ ] **Step 4: Run the resolver tests**

Run the Step 2 command again.

Expected: `SettingsRootTests` PASS.

- [ ] **Step 5: Commit the resolver**

```bash
git add Sources/Settings/UI/TerminalSettingsPane.swift \
  Tests/SettingsTests/SettingsRootTests.swift
git commit -m "fix(settings): resolve active Ghostty config"
```

### Task 2: Provide an AppKit-backed settings text editor

**Files:**
- Modify: `Sources/Settings/UI/SettingsPaneShell.swift`
- Modify: `Tests/SettingsTests/SettingsRootTests.swift`

- [ ] **Step 1: Add failing key-command mapping tests**

Import `AppKit` in `SettingsRootTests` and add:

```swift
@MainActor
func testSettingsTextViewMapsStandardEditingCommands() {
    func event(
        _ characters: String,
        modifiers: NSEvent.ModifierFlags = .command
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: 0
        )!
    }

    XCTAssertEqual(NustoSettingsTextView.editCommand(for: event("v")), .paste)
    XCTAssertEqual(NustoSettingsTextView.editCommand(for: event("x")), .cut)
    XCTAssertEqual(NustoSettingsTextView.editCommand(for: event("c")), .copy)
    XCTAssertEqual(NustoSettingsTextView.editCommand(for: event("a")), .selectAll)
    XCTAssertEqual(NustoSettingsTextView.editCommand(for: event("z")), .undo)
    XCTAssertEqual(
        NustoSettingsTextView.editCommand(
            for: event("z", modifiers: [.command, .shift])
        ),
        .redo
    )
    XCTAssertNil(NustoSettingsTextView.editCommand(for: event("v", modifiers: [])))
}
```

- [ ] **Step 2: Run the test and verify the editor type is missing**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  -only-testing:nustoTests/SettingsRootTests/testSettingsTextViewMapsStandardEditingCommands \
  test
```

Expected: FAIL because `NustoSettingsTextView` does not exist.

- [ ] **Step 3: Add the AppKit text view and SwiftUI bridge**

Add `import AppKit` to `SettingsPaneShell.swift`, then place these types before
`JSONEditorCard`:

```swift
final class NustoSettingsTextView: NSTextView {
    enum EditCommand: Equatable {
        case paste, cut, copy, selectAll, undo, redo
    }

    static func editCommand(for event: NSEvent) -> EditCommand? {
        guard event.type == .keyDown else { return nil }
        let modifiers = event.modifierFlags.intersection(
            .deviceIndependentFlagsMask
        )
        switch (event.charactersIgnoringModifiers, modifiers) {
        case ("v", .command): return .paste
        case ("x", .command): return .cut
        case ("c", .command): return .copy
        case ("a", .command): return .selectAll
        case ("z", .command): return .undo
        case ("z", [.command, .shift]): return .redo
        default: return nil
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self,
              let command = Self.editCommand(for: event) else {
            return super.performKeyEquivalent(with: event)
        }
        switch command {
        case .paste: paste(nil)
        case .cut: cut(nil)
        case .copy: copy(nil)
        case .selectAll: selectAll(nil)
        case .undo: undoManager?.undo()
        case .redo: undoManager?.redo()
        }
        return true
    }
}

struct SettingsTextEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true

        let textView = NustoSettingsTextView()
        textView.delegate = context.coordinator
        textView.string = text
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.textColor = NSColor(Palette.foreground)
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = $text
        guard let textView = scrollView.documentView as? NustoSettingsTextView,
              textView.string != text else { return }
        let selection = textView.selectedRange()
        textView.string = text
        let location = min(selection.location, text.utf16.count)
        let length = min(selection.length, text.utf16.count - location)
        textView.setSelectedRange(NSRange(location: location, length: length))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text.wrappedValue = textView.string
        }
    }
}
```

Replace the `TextEditor` inside `JSONEditorCard` with:

```swift
SettingsTextEditor(text: $text)
    .frame(minHeight: 220)
    .settingsInsetSurface()
```

- [ ] **Step 4: Run Settings and existing rename-field editing tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  -only-testing:nustoTests/SettingsRootTests \
  -only-testing:nustoTests/TabRenameFieldPasteTests test
```

Expected: both suites PASS.

- [ ] **Step 5: Commit the editor**

```bash
git add Sources/Settings/UI/SettingsPaneShell.swift \
  Tests/SettingsTests/SettingsRootTests.swift
git commit -m "fix(settings): restore editor commands"
```

### Task 3: Wire Terminal Clear, Reload, and stable file state

**Files:**
- Modify: `Sources/Settings/UI/TerminalSettingsPane.swift`
- Modify: `Sources/Settings/UI/SettingsPaneShell.swift`
- Modify: `Resources/Localizable.xcstrings`
- Modify: `Tests/SettingsTests/SettingsRootTests.swift`

- [ ] **Step 1: Add failing draft-state tests**

Add this state type expectation to `SettingsRootTests`:

```swift
func testTerminalConfigDraftClearSaveAndReloadState() {
    var draft = TerminalConfigDraft(loadedText: "font-size = 14")
    XCTAssertFalse(draft.isDirty)

    draft.clear()
    XCTAssertEqual(draft.text, "")
    XCTAssertTrue(draft.isDirty)
    XCTAssertFalse(draft.canReload)

    draft.markSaved()
    XCTAssertFalse(draft.isDirty)
    XCTAssertTrue(draft.canReload)

    draft.replaceFromDisk("font-size = 15")
    XCTAssertEqual(draft.text, "font-size = 15")
    XCTAssertFalse(draft.isDirty)
}
```

- [ ] **Step 2: Run the draft test and verify the type is missing**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  -only-testing:nustoTests/SettingsRootTests/testTerminalConfigDraftClearSaveAndReloadState \
  test
```

Expected: FAIL because `TerminalConfigDraft` does not exist.

- [ ] **Step 3: Implement draft state and Terminal actions**

Add beside `GhosttyConfigStore`:

```swift
struct TerminalConfigDraft {
    var text: String
    private(set) var persistedText: String

    init(loadedText: String) {
        text = loadedText
        persistedText = loadedText
    }

    var isDirty: Bool { text != persistedText }
    var canReload: Bool { !isDirty }

    mutating func clear() {
        text = ""
    }

    mutating func resetToDefaults() {
        text = GhosttyConfigStore.defaultsTemplate
    }

    mutating func markSaved() {
        persistedText = text
    }

    mutating func replaceFromDisk(_ value: String) {
        text = value
        persistedText = value
    }
}
```

Initialize `TerminalSettingsPane` with one stable store and draft:

```swift
struct TerminalSettingsPane: View {
    private let store: GhosttyConfigStore
    @State private var draft: TerminalConfigDraft
    @State private var saveError: String?

    init(store: GhosttyConfigStore = GhosttyConfigStore()) {
        self.store = store
        do {
            let value = try store.load()
            _draft = State(initialValue: TerminalConfigDraft(loadedText: value))
            _saveError = State(initialValue: nil)
        } catch {
            _draft = State(initialValue: TerminalConfigDraft(loadedText: ""))
            _saveError = State(initialValue: error.localizedDescription)
        }
    }
```

Bind `JSONEditorCard.text` to `$draft.text`, label `store.fileURL.path`, and add
the actions:

```swift
onSave: {
    do {
        try store.save(draft.text)
        draft.markSaved()
        saveError = nil
    } catch {
        saveError = error.localizedDescription
    }
},
onResetDefaults: { draft.resetToDefaults() },
onClear: { draft.clear() },
onReload: {
    do {
        draft.replaceFromDisk(try store.load())
        saveError = nil
    } catch {
        saveError = error.localizedDescription
    }
},
isReloadDisabled: !draft.canReload
```

Extend `JSONEditorCard` with defaulted Terminal-only actions:

```swift
let onClear: (() -> Void)?
let onReload: (() -> Void)?
let isReloadDisabled: Bool

init(
    label: String,
    placeholder: String,
    text: Binding<String>,
    saveError: Binding<String?>,
    onSave: @escaping () -> Void,
    onResetDefaults: @escaping () -> Void,
    onClear: (() -> Void)? = nil,
    onReload: (() -> Void)? = nil,
    isReloadDisabled: Bool = false
) {
    self.label = label
    self.placeholder = placeholder
    _text = text
    _saveError = saveError
    self.onSave = onSave
    self.onResetDefaults = onResetDefaults
    self.onClear = onClear
    self.onReload = onReload
    self.isReloadDisabled = isReloadDisabled
}
```

Render Reload and Clear before Reset and Save when their closures are present.
Use new localization keys `settings.editor.reload` and
`settings.editor.clear`, with English values `Reload` / `Clear` and Simplified
Chinese values `重新载入` / `清空`.

- [ ] **Step 4: Run Settings tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  -only-testing:nustoTests/SettingsRootTests test
```

Expected: PASS.

- [ ] **Step 5: Commit Terminal actions**

```bash
git add Sources/Settings/UI/TerminalSettingsPane.swift \
  Sources/Settings/UI/SettingsPaneShell.swift \
  Resources/Localizable.xcstrings \
  Tests/SettingsTests/SettingsRootTests.swift
git commit -m "feat(settings): edit active Ghostty config"
```

### Task 4: Route `Command-,` and the application menu through `openSettings`

**Files:**
- Modify: `Sources/Shortcuts/ShortcutHandler.swift`
- Modify: `Sources/App/NustoMenuActions.swift`
- Modify: `Sources/App/MainMenuBuilder.swift`
- Modify: `Sources/Window/MainWindowController.swift`
- Modify: `Tests/SettingsTests/ShortcutDefinitionsTests.swift`
- Modify: `Tests/AppTests/MainWindowControllerTests.swift`

- [ ] **Step 1: Add failing routing and menu tests**

Add to `ShortcutDefinitionsTests`:

```swift
func testBuiltinIncludesCommandCommaSettingsBinding() {
    let match = ShortcutDefinitions.builtin.first {
        $0.key == ","
            && $0.modifiers == [.command]
            && {
                if case .openSettings = $0.action { return true }
                return false
            }()
    }
    XCTAssertNotNil(match)
}
```

Add to `MainWindowControllerTests`:

```swift
@MainActor
func testSettingsRequestPostsNotificationOnModernMacOS() throws {
    try XCTSkipUnless(
        ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)
        )
    )
    let expectation = expectation(
        forNotification: .nustoRequestOpenSettings,
        object: nil
    )

    SettingsWindowRequest.open()

    wait(for: [expectation], timeout: 1)
}

@MainActor
func testApplicationMenuSettingsUsesExplicitNustoAction() throws {
    let menu = MainMenuBuilder.build()
    let appMenu = try XCTUnwrap(menu.items.first?.submenu)
    let settingsItem = try XCTUnwrap(
        appMenu.items.first {
            $0.action == #selector(NustoMenuActions.openSettings(_:))
        }
    )

    XCTAssertEqual(settingsItem.keyEquivalent, ",")
    XCTAssertEqual(settingsItem.keyEquivalentModifierMask, [.command])
}
```

- [ ] **Step 2: Run the routing tests and verify the new request API is missing**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  -only-testing:nustoTests/ShortcutDefinitionsTests \
  -only-testing:nustoTests/MainWindowControllerTests/testSettingsRequestPostsNotificationOnModernMacOS \
  -only-testing:nustoTests/MainWindowControllerTests/testApplicationMenuSettingsUsesExplicitNustoAction \
  test
```

Expected: FAIL because `SettingsWindowRequest`,
`.nustoRequestOpenSettings`, and `NustoMenuActions.openSettings` do not exist.

- [ ] **Step 3: Implement the unified Settings request**

Add the notification and request next to the existing settings notification in
`ShortcutHandler.swift`:

```swift
extension Notification.Name {
    static let nustoRequestOpenSettings =
        Notification.Name("nustoRequestOpenSettings")
}

@MainActor
enum SettingsWindowRequest {
    static func open() {
        NSApp.activate(ignoringOtherApps: true)
        if #available(macOS 14.0, *) {
            NotificationCenter.default.post(
                name: .nustoRequestOpenSettings,
                object: nil
            )
        } else {
            NSApp.sendAction(
                NSSelectorFromString("showSettingsWindow:"),
                to: nil,
                from: nil
            )
        }
    }
}
```

Change `ShortcutHandler`'s `.openSettings` case to:

```swift
case .openSettings:
    SettingsWindowRequest.open()
```

Add to `NustoMenuActions`:

```swift
@objc func openSettings(_ sender: Any?) {
    SettingsWindowRequest.open()
}
```

Change the application-menu Settings item's action to:

```swift
action: #selector(NustoMenuActions.openSettings(_:))
```

- [ ] **Step 4: Add the SwiftUI `openSettings` bridge**

Add to `MainWindowController.swift`:

```swift
@available(macOS 14.0, *)
private struct SettingsOpenBridge: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onReceive(
                NotificationCenter.default.publisher(
                    for: .nustoRequestOpenSettings
                )
            ) { _ in
                openSettings()
            }
    }
}
```

Insert it into `WindowRootView`'s root `ZStack`:

```swift
if #available(macOS 14.0, *) {
    SettingsOpenBridge()
}
```

- [ ] **Step 5: Run routing and menu tests**

Run the Step 2 command again.

Expected: PASS.

- [ ] **Step 6: Commit Settings opening**

```bash
git add Sources/Shortcuts/ShortcutHandler.swift \
  Sources/App/NustoMenuActions.swift \
  Sources/App/MainMenuBuilder.swift \
  Sources/Window/MainWindowController.swift \
  Tests/SettingsTests/ShortcutDefinitionsTests.swift \
  Tests/AppTests/MainWindowControllerTests.swift
git commit -m "fix(settings): open with command comma"
```

### Task 5: Regression and macOS smoke verification

**Files:**
- No source changes expected

- [ ] **Step 1: Run focused regression suites**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  -only-testing:nustoTests/SettingsRootTests \
  -only-testing:nustoTests/SettingsStoreTests \
  -only-testing:nustoTests/ShortcutDefinitionsTests \
  -only-testing:nustoTests/TabRenameFieldPasteTests \
  -only-testing:nustoTests/MainWindowControllerTests test
```

Expected: all selected tests PASS with zero failures.

- [ ] **Step 2: Build the app**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug \
  -destination 'platform=macOS' build
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 3: Perform the live Settings smoke test**

Launch the just-built app and verify:

1. Press `Command-,`; one Settings window opens or the existing one comes
   forward.
2. The Terminal pane displays the non-empty `~/.config/ghostty/config` on a
   machine where the preferred Application Support file is empty.
3. `Command-V`, `Command-A`, `Command-Z`, and `Shift-Command-Z` work in the
   editor.
4. Clear changes only the draft; Save writes an empty file.
5. Reset restores the template in the draft.
6. Reload is enabled only when the draft is clean and re-reads external
   changes.
7. Restart Nusto and confirm the saved Ghostty settings take effect.

- [ ] **Step 4: Verify repository hygiene**

Run:

```bash
git diff --check
git status --short --branch
```

Expected: no uncommitted changes and the branch contains only the design,
implementation-plan, and focused implementation commits.
