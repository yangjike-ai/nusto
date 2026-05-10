# UI Pass — Plan 2: macOS Menu Bar

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a real macOS menu bar (currently empty because `NustoApp` only declares a `Settings` scene) with File / Edit / View / Window / Help menus, including the close-pane commands needed by Plan 3.

**Architecture:** Build the menu programmatically in `AppDelegate.applicationDidFinishLaunching` using `NSMenu`/`NSMenuItem` and assign to `NSApp.mainMenu`. Wire menu actions to either AppModel calls (window-level: New Window, New Pane) or to the responder chain (pane-level: Close Pane, Split Right) via existing `NotificationCenter.default.post(...)` posts that the focused PaneTreeView already listens to.

**Tech Stack:** Swift 5.10 + AppKit (`NSMenu`, `NSMenuItem`, `NSApp`), Foundation, `NotificationCenter`, existing `Notification.Name` constants in `Sources/Pane/PaneNotifications.swift` (or wherever `.nustoSplitRight` etc. are declared).

**Spec:** `docs/superpowers/specs/2026-05-11-pane-ux-and-platform-pass-design.md` (§A.1)

**Depends on:** Plan 1 (for `String(localized:)` of menu titles).

---

## Verification commands

| Purpose | Command |
| --- | --- |
| Build | `xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 \| tail -10` |
| Run app for manual verify | Build target, then `open /Users/quying/Library/Developer/Xcode/DerivedData/nusto-*/Build/Products/Debug/Nusto.app` |
| Regenerate xcodeproj | `cd /Users/quying/work/gitlab/nusto && xcodegen generate` |

---

## Task 1: Locate `.nustoSplitRight` and friends; add `.nustoClosePane` siblings

**Files:**
- Modify: wherever `Notification.Name.nustoSplitRight` is declared (check `Sources/Pane/` or grep)

The right-click menu in `GhosttyTerminalView` already posts `.nustoSplitRight / .nustoSplitLeft / .nustoSplitDown / .nustoSplitUp` via `NotificationCenter.default.post(...)`. Add three new names following the same convention.

- [ ] **Step 1: Find existing notifications**

```bash
grep -n "nustoSplitRight\|nustoSplitDown" Sources/**/*.swift | head -10
```

Locate the file declaring `extension Notification.Name { ... }`. Read its full content.

- [ ] **Step 2: Add new names**

Append to the same extension:

```swift
extension Notification.Name {
    // ... existing ...

    static let nustoClosePane = Notification.Name("nustoClosePane")
    static let nustoCloseOtherPanes = Notification.Name("nustoCloseOtherPanes")
    static let nustoCloseAllPanesInWorkspace = Notification.Name("nustoCloseAllPanesInWorkspace")
}
```

- [ ] **Step 3: Build to verify it compiles**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -8
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 4: Commit**

```bash
git add Sources/Pane/PaneNotifications.swift  # adjust path if different
git commit -m "$(cat <<'EOF'
pane: declare close-related notification names

Sibling to existing .nustoSplitRight etc. Used by Plan 2's menu bar
and Plan 3's right-click chrome menu to fan out to whichever pane is
focused via the responder chain.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 2: AppModel handles close notifications

**Files:**
- Modify: `Sources/App/AppModel.swift`

`AppModel` already listens to `.nustoSplitRight` and friends in its init / setup. Add three matching observers that route to existing close logic.

- [ ] **Step 1: Locate the existing observer setup**

```bash
grep -n "nustoSplitRight\|addObserver" Sources/App/AppModel.swift | head -10
```

- [ ] **Step 2: Add three observers**

Wherever the existing `.nustoSplitRight` observer is registered (likely in `AppModel.init` or a helper called from init), add:

```swift
NotificationCenter.default.addObserver(
    forName: .nustoClosePane, object: nil, queue: .main
) { [weak self] _ in
    guard let self = self,
          let focused = self.workspaces.activeWorkspace?.paneTree.focusedPaneId else { return }
    self.closePaneCascading(paneId: focused)
}

NotificationCenter.default.addObserver(
    forName: .nustoCloseOtherPanes, object: nil, queue: .main
) { [weak self] _ in
    guard let self = self,
          let ws = self.workspaces.activeWorkspace,
          let focused = ws.paneTree.focusedPaneId else { return }
    let others = ws.paneTree.allPaneIds.filter { $0 != focused }
    for id in others { self.closePaneCascading(paneId: id) }
}

NotificationCenter.default.addObserver(
    forName: .nustoCloseAllPanesInWorkspace, object: nil, queue: .main
) { [weak self] _ in
    guard let self = self,
          let ws = self.workspaces.activeWorkspace else { return }
    for id in ws.paneTree.allPaneIds {
        self.closePaneCascading(paneId: id)
    }
}
```

If `workspaces.activeWorkspace` is named differently (e.g. `currentWorkspace` or via `activeId` lookup), match the project's actual API — read `WorkspaceController` to confirm.

- [ ] **Step 3: Build to verify compile**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -10
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 4: Commit**

```bash
git add Sources/App/AppModel.swift
git commit -m "$(cat <<'EOF'
app: handle close-pane notifications in AppModel

Three observers route .nustoClosePane / .nustoCloseOtherPanes /
.nustoCloseAllPanesInWorkspace to closePaneCascading on the focused
workspace. Plan 2's menu bar and Plan 3's chrome context menu both
post these.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 3: Add the menu strings to the catalog

**Files:**
- Modify: `Resources/Localizable.xcstrings`

Per Plan 1's convention (`docs/i18n.md`), all menu titles localize.

- [ ] **Step 1: Add entries**

Add to `Resources/Localizable.xcstrings` `strings` map (next to existing keys from Plan 1):

```json
"menu.app.about" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "About Nusto" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "关于 Nusto" } } } },
"menu.app.settings" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Settings…" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "设置…" } } } },
"menu.app.quit" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Quit Nusto" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "退出 Nusto" } } } },

"menu.file" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "File" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "文件" } } } },
"menu.file.newWindow" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "New Window" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "新建窗口" } } } },
"menu.file.newPane" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "New Pane" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "新建面板" } } } },
"menu.file.splitRight" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Split Right" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "向右拆分" } } } },
"menu.file.splitDown" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Split Down" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "向下拆分" } } } },
"menu.file.closePane" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Close Pane" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "关闭面板" } } } },
"menu.file.closeOtherPanes" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Close Other Panes" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "关闭其他面板" } } } },
"menu.file.closeAllPanes" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Close All Panes" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "关闭所有面板" } } } },
"menu.file.closeWindow" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Close Window" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "关闭窗口" } } } },

"menu.edit" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Edit" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "编辑" } } } },
"menu.edit.copy" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Copy" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "复制" } } } },
"menu.edit.paste" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Paste" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "粘贴" } } } },
"menu.edit.selectAll" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Select All" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "全选" } } } },

"menu.view" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "View" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "视图" } } } },

"menu.window" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Window" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "窗口" } } } },
"menu.window.minimize" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Minimize" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "最小化" } } } },
"menu.window.zoom" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Zoom" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "缩放" } } } },

"menu.help" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Help" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "帮助" } } } }
```

- [ ] **Step 2: Build to confirm catalog parses**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -8
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 3: Commit**

```bash
git add Resources/Localizable.xcstrings
git commit -m "$(cat <<'EOF'
i18n: add menu bar string entries

Foundation for the upcoming AppDelegate menu bar setup.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 4: Build the menu bar in AppDelegate

**Files:**
- Create: `Sources/App/MainMenuBuilder.swift`
- Modify: `Sources/App/AppDelegate.swift`

Extract menu construction into its own file so AppDelegate stays small. The builder takes no dependencies beyond AppKit and Foundation, plus access to `Selector` strings.

- [ ] **Step 1: Create `Sources/App/MainMenuBuilder.swift`**

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import AppKit
import Foundation

/// Builds the application's main menu (top-of-screen on macOS).
/// Construction happens once at launch and is assigned to `NSApp.mainMenu`.
@MainActor
enum MainMenuBuilder {
    static func build() -> NSMenu {
        let main = NSMenu()
        main.addItem(appMenuItem())
        main.addItem(fileMenuItem())
        main.addItem(editMenuItem())
        main.addItem(viewMenuItem())
        main.addItem(windowMenuItem())
        main.addItem(helpMenuItem())
        return main
    }

    // MARK: - App menu (first item, appears as "Nusto" in the bar)

    private static func appMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Nusto")

        menu.addItem(NSMenuItem(
            title: String(localized: "menu.app.about"),
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        ))
        menu.addItem(.separator())

        let settings = NSMenuItem(
            title: String(localized: "menu.app.settings"),
            action: #selector(NSApplication.showSettingsWindow(_:)),
            keyEquivalent: ","
        )
        settings.keyEquivalentModifierMask = [.command]
        menu.addItem(settings)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: String(localized: "menu.app.quit"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quit.keyEquivalentModifierMask = [.command]
        menu.addItem(quit)

        item.submenu = menu
        return item
    }

    // MARK: - File menu

    private static func fileMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: String(localized: "menu.file"))

        let newWindow = NSMenuItem(
            title: String(localized: "menu.file.newWindow"),
            action: #selector(NustoMenuActions.newWindow(_:)),
            keyEquivalent: "n"
        )
        newWindow.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(newWindow)

        let newPane = NSMenuItem(
            title: String(localized: "menu.file.newPane"),
            action: #selector(NustoMenuActions.newPane(_:)),
            keyEquivalent: "t"
        )
        newPane.keyEquivalentModifierMask = [.command]
        menu.addItem(newPane)

        menu.addItem(.separator())

        let splitRight = NSMenuItem(
            title: String(localized: "menu.file.splitRight"),
            action: #selector(NustoMenuActions.splitRight(_:)),
            keyEquivalent: "d"
        )
        splitRight.keyEquivalentModifierMask = [.command]
        menu.addItem(splitRight)

        let splitDown = NSMenuItem(
            title: String(localized: "menu.file.splitDown"),
            action: #selector(NustoMenuActions.splitDown(_:)),
            keyEquivalent: "d"
        )
        splitDown.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(splitDown)

        menu.addItem(.separator())

        let closePane = NSMenuItem(
            title: String(localized: "menu.file.closePane"),
            action: #selector(NustoMenuActions.closePane(_:)),
            keyEquivalent: "w"
        )
        closePane.keyEquivalentModifierMask = [.command]
        menu.addItem(closePane)

        let closeOther = NSMenuItem(
            title: String(localized: "menu.file.closeOtherPanes"),
            action: #selector(NustoMenuActions.closeOtherPanes(_:)),
            keyEquivalent: "w"
        )
        closeOther.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(closeOther)

        let closeAll = NSMenuItem(
            title: String(localized: "menu.file.closeAllPanes"),
            action: #selector(NustoMenuActions.closeAllPanes(_:)),
            keyEquivalent: ""
        )
        menu.addItem(closeAll)

        let closeWindow = NSMenuItem(
            title: String(localized: "menu.file.closeWindow"),
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        closeWindow.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(closeWindow)

        item.submenu = menu
        return item
    }

    // MARK: - Edit menu

    private static func editMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: String(localized: "menu.edit"))

        menu.addItem({
            let it = NSMenuItem(
                title: String(localized: "menu.edit.copy"),
                action: #selector(NSText.copy(_:)),
                keyEquivalent: "c")
            it.keyEquivalentModifierMask = [.command]
            return it
        }())
        menu.addItem({
            let it = NSMenuItem(
                title: String(localized: "menu.edit.paste"),
                action: #selector(NSText.paste(_:)),
                keyEquivalent: "v")
            it.keyEquivalentModifierMask = [.command]
            return it
        }())
        menu.addItem({
            let it = NSMenuItem(
                title: String(localized: "menu.edit.selectAll"),
                action: #selector(NSText.selectAll(_:)),
                keyEquivalent: "a")
            it.keyEquivalentModifierMask = [.command]
            return it
        }())

        item.submenu = menu
        return item
    }

    // MARK: - View menu (placeholder)

    private static func viewMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: String(localized: "menu.view"))
        item.submenu = menu
        return item
    }

    // MARK: - Window menu (system-managed)

    private static func windowMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: String(localized: "menu.window"))

        menu.addItem({
            let it = NSMenuItem(
                title: String(localized: "menu.window.minimize"),
                action: #selector(NSWindow.miniaturize(_:)),
                keyEquivalent: "m")
            it.keyEquivalentModifierMask = [.command]
            return it
        }())
        menu.addItem({
            let it = NSMenuItem(
                title: String(localized: "menu.window.zoom"),
                action: #selector(NSWindow.performZoom(_:)),
                keyEquivalent: "")
            return it
        }())

        item.submenu = menu

        // Tell AppKit this is the Window menu so it auto-populates the
        // window list at the bottom.
        DispatchQueue.main.async { NSApp.windowsMenu = menu }

        return item
    }

    // MARK: - Help menu

    private static func helpMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: String(localized: "menu.help"))
        item.submenu = menu

        // Tell AppKit this is the Help menu — it adds the search bar
        // automatically and indexes our other menu items so users can
        // search for "close" and find Close Pane.
        DispatchQueue.main.async { NSApp.helpMenu = menu }

        return item
    }
}
```

- [ ] **Step 2: Create `NustoMenuActions` selector target**

Create `Sources/App/NustoMenuActions.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later.

import AppKit
import Foundation

/// `@objc` selector targets for the main menu. The instance lives on the
/// AppDelegate as `menuActions`. Each method posts a notification that
/// AppModel listens for and routes to the focused workspace/pane.
@MainActor
final class NustoMenuActions: NSObject {

    @objc func newWindow(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoNewWindow, object: nil)
    }

    @objc func newPane(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoNewPane, object: nil)
    }

    @objc func splitRight(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoSplitRight, object: nil)
    }

    @objc func splitDown(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoSplitDown, object: nil)
    }

    @objc func closePane(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoClosePane, object: nil)
    }

    @objc func closeOtherPanes(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoCloseOtherPanes, object: nil)
    }

    @objc func closeAllPanes(_ sender: Any?) {
        NotificationCenter.default.post(name: .nustoCloseAllPanesInWorkspace, object: nil)
    }
}
```

- [ ] **Step 3: Add `.nustoNewWindow` and `.nustoNewPane` to the notification names file**

Same file as Task 1's notifications:

```swift
extension Notification.Name {
    // ... existing including Task 1's ...
    static let nustoNewWindow = Notification.Name("nustoNewWindow")
    static let nustoNewPane = Notification.Name("nustoNewPane")
}
```

Add observers in `AppModel.init` for both:

```swift
NotificationCenter.default.addObserver(
    forName: .nustoNewWindow, object: nil, queue: .main
) { [weak self] _ in
    self?.openNewMainWindow()  // existing API or add it
}

NotificationCenter.default.addObserver(
    forName: .nustoNewPane, object: nil, queue: .main
) { [weak self] _ in
    self?.workspaces.spawnTerminalPaneInActive()  // adjust to actual API name
}
```

If those exact APIs don't exist, find the closest equivalent (e.g. how the existing app currently spawns a new window or new terminal pane via shortcuts in `ShortcutHandler.swift`). The principle: the menu posts notifications, AppModel routes them to existing logic.

- [ ] **Step 4: Wire builder into AppDelegate**

Edit `Sources/App/AppDelegate.swift`. Add:

```swift
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appModel: AppModel  // existing
    let menuActions = NustoMenuActions()  // NEW

    func applicationDidFinishLaunching(_ notification: Notification) {
        // ... existing setup, including applyLanguageOverrideIfNeeded() from Plan 1 ...

        NSApp.mainMenu = MainMenuBuilder.build()
    }
}
```

The `menuActions` property must be retained to be reachable as a selector target. AppKit looks up the `target` of `NSMenuItem`s via the responder chain when target is nil — but our items have explicit selectors on `NustoMenuActions`, so the target needs setting. Update `NustoMenuActions`-targeted items in `MainMenuBuilder.build()` to explicitly set `it.target`:

After construction, walk the File menu items in AppDelegate and assign:

```swift
NSApp.mainMenu = MainMenuBuilder.build()
if let fileMenu = NSApp.mainMenu?.item(withTitle: String(localized: "menu.file"))?.submenu {
    for item in fileMenu.items where item.action != nil {
        // Items pointing at NustoMenuActions selectors need explicit target
        if let sel = item.action,
           NustoMenuActions.instancesRespond(to: sel) {
            item.target = menuActions
        }
    }
}
```

(Standard AppKit selectors like `NSText.copy(_:)` should remain `target: nil` — they go through the responder chain to whichever NSResponder is focused.)

- [ ] **Step 5: Regenerate xcodeproj for new files**

```bash
cd /Users/quying/work/gitlab/nusto && xcodegen generate
```

- [ ] **Step 6: Build**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -10
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 7: Manual verify**

Launch nusto. Verify:
- Top-of-screen menu bar shows: Nusto · File · Edit · View · Window · Help
- File menu opens, contains all listed items with correct shortcuts
- Help menu has the system-provided search field
- Type "close" in Help search → matches surface (Close Pane / Close Other / Close Window)
- ⌘W closes focused pane (existing behavior, now also wired through the menu)
- ⌘⌥W closes other panes
- ⌘⇧W closes the window (system selector)
- App > Settings opens Settings window (⌘,)

- [ ] **Step 8: Commit**

```bash
git add Sources/App/MainMenuBuilder.swift Sources/App/NustoMenuActions.swift \
        Sources/App/AppDelegate.swift Sources/App/AppModel.swift \
        Sources/Pane/PaneNotifications.swift \
        nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
app: add macOS menu bar with File / Edit / View / Window / Help

Adds the missing top-of-screen menu bar (NustoApp had only Settings
scene before). File menu carries Close Pane / Close Other Panes /
Close All Panes / Close Window with proper shortcuts, posting
notifications that AppModel routes to existing close logic. Help
menu auto-includes a search field that indexes other menu items —
free seventh discovery surface for close.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Self-review checklist for plan 2

- Notification names added → Task 1 ✓
- AppModel handles them → Task 2 ✓
- Strings in catalog (en + zh-Hans) → Task 3 ✓
- Menu bar shows up, items work, Help search functional → Task 4 ✓

After this plan, every Mac user instinct (look at top-of-screen) finds Close
Pane and shortcut. Plan 3 then adds the right-click and pill paths.
