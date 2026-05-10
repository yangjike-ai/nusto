# UI Pass — Plan 5: URL Click Routing

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** URL clicks in terminal route to nusto's own browser pane — smart-reuse an unbonded one in current workspace, otherwise spawn a new one to the right of the source pane. ⌘+click goes to the system browser. Plain click works without modifier (fix the existing bug).

**Architecture:** Configure Ghostty so plain click on URLs fires the `OPEN_URL` action without requiring modifier. Replace `AppModel.openURLSink` to route to a new `routeURLToBrowserPane` method that implements smart-reuse. Pass paneId through the dispatcher (currently discarded). Add percent-encoding fallback in `GhosttyActionEvent.swift` so URLs with spaces/unicode don't get silently dropped.

**Tech Stack:** Swift 5.10, libghostty config, `WKWebView`, `URLRequest`, `NSWorkspace`, `NSEvent.modifierFlags`.

**Spec:** `docs/superpowers/specs/2026-05-11-pane-ux-and-platform-pass-design.md` (§D)

**Depends on:** Plan 1 (string catalog).

---

## Verification commands

| Purpose | Command |
| --- | --- |
| Build | `xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 \| tail -10` |
| Test | `xcodebuild ... test ...` |
| Show ghostty config keys | Inspect `ghostty/include/ghostty.h` for the link-trigger field, OR look for `link-url` `mouse-shift-capture` in `ghostty/src/config/Config.zig` if available; OR test empirically by enabling each candidate. |

---

## Task 1: Pass paneId through to openURL sink

**Files:**
- Modify: `Sources/Terminal/GhosttyActionDispatcher.swift`
- Modify: `Sources/App/AppModel.swift`

The dispatcher currently discards `paneId` for `.openURL`. Pass it through.

- [ ] **Step 1: Update dispatcher signature**

In `GhosttyActionDispatcher.swift`:

```swift
var openURLSink: ((URL, UUID) -> Void)?
```

In `dispatch`:

```swift
case .openURL(let paneId, let url):
    openURLSink?(url, paneId)
```

- [ ] **Step 2: Update AppModel sink**

```swift
GhosttyActionDispatcher.shared.openURLSink = { [weak self] url, paneId in
    guard let self = self else { return }
    let modifiers = NSEvent.modifierFlags
    if modifiers.contains(.command) {
        NSWorkspace.shared.open(url)
        return
    }
    self.routeURLToBrowserPane(url, sourcePaneId: paneId)
}
```

- [ ] **Step 3: Build to verify compile (sink fn body fails — `routeURLToBrowserPane` not defined yet, that's the next task)**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -10
```

(Expect either build success or one error pointing at `routeURLToBrowserPane` — fine, fixed in Task 2.)

---

## Task 2: Smart-reuse `routeURLToBrowserPane`

**Files:**
- Modify: `Sources/App/AppModel.swift`

- [ ] **Step 1: Implement the routing method**

```swift
func routeURLToBrowserPane(_ url: URL, sourcePaneId: UUID) {
    guard let ws = workspaces.workspaces.first(where: {
        $0.paneTree.allPaneIds.contains(sourcePaneId)
    }) else { return }

    // Find existing unbonded browser pane in this workspace.
    let unbonded = ws.paneTree.allPanes.first { pane in
        pane.kind == .browser && pane.browser?.owner == .free
    }

    if let unbonded = unbonded {
        // Reuse: navigate the existing pane.
        if let webView = BrowserRegistry.shared.webView(for: unbonded.id) {
            webView.load(URLRequest(url: url))
        }
        // Also update the persisted URL so a refresh restores correctly.
        workspaces.updatePaneBrowserURL(paneId: unbonded.id, url: url.absoluteString)
        return
    }

    // No reusable pane → spawn one to the right of the source pane.
    workspaces.spawnBrowserPane(near: sourcePaneId, owner: .free, initialURL: url.absoluteString)
}
```

`workspaces.spawnBrowserPane(near:owner:initialURL:)` likely takes only `near:` and `owner:` today — extend the signature so the caller can pre-set the URL. If the existing API doesn't take `initialURL`, add a parameter and thread it through to whatever sets `pane.browser?.url`. Default to nil so existing call sites don't break.

`workspaces.updatePaneBrowserURL(paneId:url:)` may also need adding (mirror existing `updatePaneBrowserOwner`).

- [ ] **Step 2: Build & test sink path**

Build, then manually:
- Open a claude pane. Have it print a URL like `https://anthropic.com`.
- Click the URL (without modifier — see Task 4 for the trigger fix).
- Smart-reuse: opens a new browser pane to the right with that URL.
- Click another URL: same browser pane navigates.
- ⌘+click a third URL: system browser opens.

(If clicks don't fire OPEN_URL yet, Task 4 fixes that — verify after Task 4.)

- [ ] **Step 3: Commit**

```bash
git add Sources/Terminal/GhosttyActionDispatcher.swift Sources/App/AppModel.swift Sources/Workspace/WorkspaceController.swift
git commit -m "$(cat <<'EOF'
url: smart-reuse routing to in-app browser pane

URL clicks (without ⌘) route to an unbonded browser pane in the same
workspace, falling back to a fresh right-split. ⌘+click still opens
the system browser. Pane id flows through GhosttyActionDispatcher
so the route knows which pane to spawn near.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 3: URL parse fallback (percent encoding)

**Files:**
- Modify: `Sources/Terminal/GhosttyActionEvent.swift`

`GhosttyActionEvent.swift:66` silently drops URLs that fail `URL(string: raw)` (e.g. spaces, unicode). Add fallback.

- [ ] **Step 1: Update fallback**

```swift
case GHOSTTY_ACTION_OPEN_URL:
    let o = action.action.open_url
    guard o.kind == GHOSTTY_ACTION_OPEN_URL_KIND_TEXT,
          let cstr = o.url else { return nil }
    let raw = String(data: Data(bytes: cstr, count: Int(o.len)),
                     encoding: .utf8) ?? ""
    let url = URL(string: raw)
        ?? URL(string: raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
    guard let url = url else { return nil }
    return .openURL(paneId: paneId, url: url)
```

- [ ] **Step 2: Add unit test**

`Tests/Terminal/GhosttyActionEventTests.swift`:

```swift
import XCTest
@testable import nusto

final class GhosttyActionEventTests: XCTestCase {
    func test_url_withSpaces_doesNotDrop() {
        let raw = "https://example.com/path with spaces"
        let url = URL(string: raw)
            ?? URL(string: raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
        XCTAssertNotNil(url, "URL with spaces should percent-encode rather than drop")
    }
}
```

(This tests the encoding logic itself; full pipeline test requires libghostty mocking, out of scope.)

- [ ] **Step 3: Build & test**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  -only-testing:nustoTests/GhosttyActionEventTests test 2>&1 | tail -10
```

- [ ] **Step 4: Commit**

```bash
git add Sources/Terminal/GhosttyActionEvent.swift Tests/Terminal/GhosttyActionEventTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
url: percent-encode fallback in OPEN_URL parser

URLs with spaces or unicode chars now round-trip through addingPercentEncoding
when the strict URL(string:) parse fails, instead of being silently dropped.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 4: Ghostty config — fire OPEN_URL on plain click

**Files:**
- Modify: `Sources/Terminal/GhosttyApp.swift`

Currently `mouse-shift-capture` and link-trigger defaults require modifier to click URLs. Override.

- [ ] **Step 1: Identify the link-trigger config key**

```bash
grep -rn "link-url\|mouse_link\|link_trigger\|open_url" /Users/quying/work/gitlab/nusto/ghostty/src/config 2>/dev/null | head -20
```

OR look at the bundled `ghostty/include/ghostty.h` for known config option names. Likely candidates: `link-url`, `mouse-link-trigger`, or platform-specific. nusto vendors ghostty under `ghostty/`, so the source is browseable.

- [ ] **Step 2: Add override in GhosttyApp.init**

```swift
let overrides = """
background-opacity = 0
mouse-shift-capture = false
link-url = true
"""
overrides.withCString { ptr in
    ghostty_config_load_string(cfg, ptr, UInt(strlen(ptr)), "nusto-overrides")
}
```

(Replace `link-url = true` with whatever the actual key is. If multiple keys are needed — e.g. `link-trigger = always` — add them.)

- [ ] **Step 3: Build & manual verify**

- Open a claude pane. Print `https://anthropic.com` somewhere (e.g. ask claude to print a link).
- Plain click without modifier → opens browser pane (Task 2's smart reuse).
- ⌘+click → opens system browser.
- Hover over URL → cursor turns to pointer (existing applyMouseShape logic).

If plain click still doesn't fire `OPEN_URL`, the override key is wrong. Try alternates one at a time. The acceptance criteria is "plain click triggers OPEN_URL". If no Ghostty config achieves that, fall back to the manual URL-click detection plan: implement `mouseUp(_:)` in `GhosttyTerminalView` that uses `surface?.cellAt(x:y:)` to read the cell under cursor and check if it's part of a hyperlink (Ghostty exposes hyperlink data per cell). This is a non-trivial implementation; document and only fall back if Step 2 fails after exhaustive key search.

- [ ] **Step 4: Commit**

```bash
git add Sources/Terminal/GhosttyApp.swift
git commit -m "$(cat <<'EOF'
ghostty: enable plain-click URL trigger

Adds link-url config override so plain mouse-down on a URL fires the
OPEN_URL action without requiring ⌘ to be held. Without this, our
new sink (Plan 5 Task 2) would never fire.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Self-review checklist for plan 5

- paneId threaded through dispatcher → Task 1 ✓
- Smart-reuse routing → Task 2 ✓
- URL parse fallback → Task 3 ✓
- Ghostty plain-click trigger → Task 4 ✓

After Plan 5: clicking links in claude/codex/shell terminal lands in nusto's
own browser pane (in-app), with ⌘+click escaping to the system browser.
