# Web Browser Pane — Phase 1 Status (2026-05-08)

Branch: `feat/web-browser-pane`
Plan: `docs/superpowers/plans/2026-05-08-web-browser-pane.md`
Spec: `docs/superpowers/specs/2026-05-08-web-browser-pane-design.md`

24 commits ahead of `master` (22 implementation commits, plus the spec + plan commits at the base).

## Verified end-to-end

- **Build:** `xcodebuild -scheme nusto build -destination 'generic/platform=macOS'` → BUILD SUCCEEDED. No new warnings; only two pre-existing repo-level warnings (AppIntents metadata stub, "Validate Release Server Base URL" run-script outputs).
- **Tests:** `xcodebuild -scheme nusto test -destination 'platform=macOS'` → 542/542 passed in 12.3s. The historically flaky `WorkspacePersistenceTests.testPersistence_returnsEmpty_whenFileMissing` and the `HeartbeatControllerTests` cases both passed cleanly this run.
- **`nusto-mcp` binary:** bundled at `Nusto.app/Contents/Resources/nusto-mcp` (113 KB, Mach-O 64-bit arm64).
- **MCP handshake:** stdio `initialize` returns `serverInfo: { name: "nusto-mcp", version: "0.1.0" }`. `tools/list` returns all 13 browser tools: `browser_navigate`, `browser_back`, `browser_forward`, `browser_reload`, `browser_url`, `browser_title`, `browser_snapshot`, `browser_click`, `browser_fill`, `browser_evaluate`, `browser_screenshot`, `browser_console_logs`, `browser_list`. The handshake works without a live socket — verbs would obviously fail to dispatch without one, but discovery + framing is healthy.

## Smoke-tested only (not GUI-verified in this run)

Task 34's manual checklist requires an interactive `Nusto.app` window. It was not run. Coverage of those flows is currently:

- **Tested in unit suite (proxy for behavior):** `Pane.BrowserState` codable round-trip, `BrowserRegistry` register/lookup, `WorkspaceController.spawnBrowserPane`, `WorkspaceController.updatePaneBrowserOwner` (hand / release / reject-on-terminal), workspace persistence round-trip with bonded + free browser panes, orphan-reset on load, session hue determinism, JSON-RPC framing, verb dispatcher routing, `PaneAIRegistry` session-id stability.
- **Not exercised in CI / headless smoke:**
  - ⌘B and sidebar context menu spawning a browser pane visually.
  - Live WKWebView verbs (`browser_navigate` / `browser_click` / `browser_screenshot`) hitting a real page.
  - ⌥⌘I DevTools toast hint.
  - Right-click swatch context menu (`Hand to claude`, `Release`).
  - Close-terminal-with-bonded-browser confirm sheet.
  - Persistence reload visually restoring the last URL.

These should be re-checked manually before tagging a release; nothing in the codebase suggests they're broken, but they have no automated coverage.

## Known limitations carried over from the plan

- **Universal binary deferred.** `nusto-mcp` is built for the host arch only (currently arm64). Plan acknowledges this is fine for v1; for distribution we'll need to lipo with x86_64 or accept arm64-only builds.
- **`nusto-mcp` is single-file `main.swift`.** Deliberately kept minimal; no module structure. Refactor is fine when a second binary or shared lib needs it.
- **Programmatic ⌥⌘I DevTools toggle uses no private APIs.** v1 ships `isInspectable = true` plus a toast hint that points users at right-click → Inspect Element. Real keybinding would require private Inspector APIs.
- **Per-pane AI session id falls back to `paneId` UUID** when `PaneAIRegistry` doesn't yet have a session id — acceptable v1 behavior since each pane maps 1:1 to a session in the current model.
- **Same-origin navigation handling:** `target=_blank` and `window.open` keep the navigation in the same pane. Cmd-click instead splits a new free pane next to the current one. This is intentional but means non-modifier links to popups won't open separate panes.

## Pre-existing flakes accepted

- `WorkspacePersistenceTests.testPersistence_returnsEmpty_whenFileMissing` — flaky on slow disks; passed today.
- `HeartbeatControllerTests` — timing-dependent; passed today.

If they flake on a future run with no other failures, accept and move on.

## What was not done in this verification pass

- Did not run a real GUI smoke (Task 34 steps 1–3) — environment can't drive AppKit.
- Did not lipo / archive a release build.
- Did not push to remote.

## Plan checkbox state after this pass

109 / 113 top-level steps marked complete in the plan. The 4 remaining unchecked are Task 34 steps 1-3 (manual GUI smoke) and Task 35 step 3 (final cleanup commit — none needed).
