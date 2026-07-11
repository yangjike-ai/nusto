# Nusto Secondary UI and Cutover Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Apply Deep Glass coherently to every secondary surface, verify browser/terminal/accessibility behavior, then remove the developer flag and legacy branch for one unconditional release.

**Architecture:** Shared panel/popover/modal primitives cover secondary chrome while retaining each feature's data and behavior. A checked manifest prevents forgotten panels. Final cutover is destructive only to the old visual branch: it first requires approved surface, performance, updater, and coverage evidence; then it collapses every root to Deep Glass and reruns the full matrix.

**Tech Stack:** SwiftUI `NavigationSplitView`/Form, AppKit panels, Metal Atlas renderer unchanged, WebKit, XCTest, `xcodebuild`, Instruments/manual QA

## Global Constraints

- Memory Atlas graph data, Metal rendering semantics, filters, and detail meaning remain unchanged.
- Settings catalog/search routing and every existing preference remain.
- Remote, Quota, Update, Palette, popover, modal, browser, and toast behavior remain; only presentation/observation boundaries change.
- Browser `WKWebView` instances stay live; close paths release registry entries.
- No surface can remain legacy-only at cutover; no double-mounted roots; no long-lived hidden/user toggle.
- Unexpected desktop-blur loss with Reduce Transparency off blocks release and is judged by manual QA plus request diagnostics, not a programmatic CGS success claim.
- After creating, deleting, or moving any Swift/test file, run `./scripts/regenerate-xcodeproj.sh` before the first `xcodebuild`; stage only that task's files plus `nusto.xcodeproj/project.pbxproj`.
- Until final cutover, every existing root retains its legacy body and selects exactly one legacy or V2 child from the injected process mode; direct in-place restyling outside that branch is forbidden.

---

## Coverage manifest

- Atlas: `AtlasFullModeContainer`, `AtlasFullMode`, `AtlasToolbar`, `AtlasProjectSidebar`, `AtlasDetailPanel`, `EmptyAtlasView`, `GraphLabelOverlay`, `MemoryPickerSheet`, `MemoryInlinePicker`, `SaveSelectionAsMemory`.
- Settings: `SettingsRoot`, `SettingsPaneShell`, General, Appearance, Terminal, Shortcuts, Atlas, Browser, About, Quota, and Remote panes.
- Titlebar/status: `MainWindowController.TitlebarAccessoryView`, `QuotaBarView`, `RemoteStatusButton`, `UpdateStatusButton`.
- Palette: `PaletteHost`, `ContextSearchResults`.
- Popovers: `FrostedPopover`, Context popover, Model Switcher, Subagent surfaces, Quota/Remote/Update popover bodies.
- Modals/ephemeral: `ModalScrim`, Workspace/Tab close panels, `QuotaInstallModal`, `PaneCloseHint`, `UndoCloseToast`, `FooterToastBar`, `CopiedToast`.
- Main ancillary: `PaneTreeView`, `PaneFooterBar`, `PaneProgressLine`, `SplitDividerOverlay`, `PaneSearchOverlay`, `PaneExitedBar`, `EmptyWorkspaceView`, browser footer/chrome/ownership/context menu.

## File structure

- Create `Sources/Aesthetic/DeepGlassSurfaceDescriptor.swift`: testable root ID and mutually-exclusive factories; reuse the single `DeepGlassSurface`/policy from the main-shell plan.
- Modify exact files named in each task below; no task may use an unlisted directory-wide wildcard.
- Create `Tests/AestheticTests/DeepGlassCoverageTests.swift`: manifest and root-mode coverage.
- Create `Tests/AppTests/SecondarySurfaceRoutingTests.swift`.
- Create `Tests/AppTests/BrowserRegistryLifecycleTests.swift`.
- Create `docs/superpowers/evidence/2026-07-11-nusto-ui-coverage.json`.
- Modify `docs/smoke-test.md` with the final visual/accessibility/performance matrix.

### Task 1: Shared secondary-surface primitives and coverage test

**Files:**
- Create: `Sources/Aesthetic/DeepGlassSurfaceDescriptor.swift`
- Create: `Tests/AestheticTests/DeepGlassCoverageTests.swift`

**Interfaces:**
- Consumes: `.deepGlassSurface(role:policy:)` from the main-shell plan for panel/popover/modal roles.
- Produces: `DeepGlassSurfaceDescriptor` with legacy and V2 root factories.

- [ ] **Step 1: Write the manifest test**

```swift
func testCoverageManifestContainsEveryRequiredSurface() {
    let descriptors = DeepGlassCoverage.descriptors
    XCTAssertEqual(Set(descriptors.map(\.id)), Set(DeepGlassCoverage.requiredSurfaceIDs))
    for descriptor in descriptors {
        let spy = RootFactorySpy()
        descriptor.route(mode: .legacy, factory: spy)
        XCTAssertEqual(spy.legacyCalls, 1)
        XCTAssertEqual(spy.deepGlassCalls, 0)
    }
}
```

`requiredSurfaceIDs` lists concrete roots, not seven groups: `atlas-full`, `memory-picker`, `memory-inline`, `memory-save`, `settings-root`, `quota-status`, `remote-status`, `update-status`, `palette`, `context-popover`, `model-switcher`, `subagent`, `workspace-close`, `tab-close`, `quota-install`, `pane-undo`, `toasts`, `pane-chrome`, `browser-chrome`, and `empty-workspace`. `DeepGlassCoverage.descriptors` is assembled from each real root type's static descriptor; factory spies prove routing executes only one closure.

- [ ] **Step 2: Run and confirm missing primitives**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/DeepGlassCoverageTests test`

Expected: FAIL.

- [ ] **Step 3: Implement shared roles**

Each V2 root consumes the single environment `DeepGlassPolicy` and shared `.deepGlassSurface(role:)`. It never reads only one accessibility value independently. Use semantic separators/focus rings; no scan lines, corner brackets, letterform tags, or continuous glow.

- [ ] **Step 4: Run Aesthetic tests and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test`

Expected: PASS.

```bash
git add Sources/Aesthetic/DeepGlassSurfaceDescriptor.swift Tests/AestheticTests/DeepGlassCoverageTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "feat: add shared Deep Glass secondary surfaces"
```

### Task 2: Atlas chrome conversion

**Files:**
- Modify: `Sources/Atlas/UI/AtlasFullModeContainer.swift`
- Modify: `Sources/Atlas/UI/AtlasFullMode.swift`
- Modify: `Sources/Atlas/UI/AtlasGraphView.swift`
- Modify: `Sources/Atlas/UI/AtlasToolbar.swift`
- Modify: `Sources/Atlas/UI/AtlasProjectSidebar.swift`
- Modify: `Sources/Atlas/UI/AtlasDetailPanel.swift`
- Modify: `Sources/Atlas/UI/EmptyAtlasView.swift`
- Modify: `Sources/Atlas/UI/GraphLabelOverlay.swift`
- Modify: `Sources/Atlas/Modes/MemoryPickerSheet.swift`
- Modify: `Sources/Atlas/Modes/MemoryInlinePicker.swift`
- Modify: `Sources/Atlas/Modes/SaveSelectionAsMemory.swift`
- Test: `Tests/AtlasTests/AtlasFilterStateTests.swift`
- Test: `Tests/AestheticTests/DeepGlassCoverageTests.swift`

- [ ] **Step 1: Add behavior snapshots for filter/detail/empty/loading states**

Retain existing `AtlasFilterState` semantic tests. Extract a pure `AtlasDisplayState` reducer for loading/empty/selection/detail routing and test it; visual appearance is verified manually because the repo has no snapshot framework.

- [ ] **Step 2: Apply shared toolbar/sidebar/inspector treatments**

Create/branch V2 chrome beneath each Atlas root while leaving the legacy child untouched when mode is legacy. Add Release-default legacy and Debug-flag V2 routing tests before modifying visuals. Do not change `GraphMetalView`, `GraphRenderer`, shaders, edge builder, layout engine, or hit testing. Use system UI typography for chrome and monospaced text only for paths/metrics.

- [ ] **Step 3: Run Atlas and coverage tests**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test`

Expected: PASS.

- [ ] **Step 4: Commit Atlas chrome**

```bash
git add Sources/Atlas/UI Sources/Atlas/Modes Tests/AtlasTests Tests/AestheticTests/DeepGlassCoverageTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "feat: restyle Memory Atlas with Deep Glass"
```

### Task 3: Settings NavigationSplitView conversion

**Files:**
- Modify: `Sources/Settings/UI/SettingsRoot.swift`
- Modify: `Sources/Settings/UI/SettingsPaneShell.swift`
- Modify: `Sources/Settings/UI/GeneralPane.swift`
- Modify: `Sources/Settings/UI/AppearancePane.swift`
- Modify: `Sources/Settings/UI/TerminalSettingsPane.swift`
- Modify: `Sources/Settings/UI/ShortcutsSettingsPane.swift`
- Modify: `Sources/Settings/UI/AtlasSettingsPane.swift`
- Modify: `Sources/Settings/UI/BrowserSettingsPane.swift`
- Modify: `Sources/Settings/UI/AboutPane.swift`
- Modify: `Sources/Quota/UI/QuotaSettingsPane.swift`
- Modify: `Sources/Remote/UI/RemoteSettingsPane.swift`
- Test: `Tests/SettingsTests/SettingsRootTests.swift`
- Test: `Tests/SettingsTests/SettingsModelTests.swift`

- [ ] **Step 1: Lock catalog and search routing**

Extract `SettingsNavigationModel` and `SettingsRoute.resolve(rowID:) -> (pane: SettingsPane, anchor: String?)`. Test every catalog row resolves to the same pane/anchor without inspecting private SwiftUI `@State`; add Release-default legacy and Debug-flag V2 routing tests.

- [ ] **Step 2: Run Settings tests before implementation**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/SettingsRootTests -only-testing:nustoTests/SettingsModelTests test`

Expected: existing tests pass; the new NavigationSplitView structure assertion fails.

- [ ] **Step 3: Replace only the visual shell**

In the V2 branch, use macOS 13-compatible `NavigationSplitView` and Form-style sections. The legacy branch stays byte-for-byte visible when mode is legacy. Preserve `SettingsPane`, catalog, search, selection, deep-link routing, and bindings. Inject the same process mode into the Settings scene.

- [ ] **Step 4: Run Settings suite and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test`

Expected: PASS.

```bash
git add Sources/Settings/UI Sources/Quota/UI/QuotaSettingsPane.swift Sources/Remote/UI/RemoteSettingsPane.swift Tests/SettingsTests nusto.xcodeproj/project.pbxproj
git commit -m "feat: rebuild Settings with native split navigation"
```

### Task 4: Status, palette, popovers, modals, and ancillary chrome

**Files:**
- Modify: `Sources/Window/MainWindowController.swift`
- Modify: `Sources/Quota/UI/QuotaBarView.swift`, `Sources/Remote/UI/RemoteStatusButton.swift`, `Sources/Update/UI/UpdateStatusButton.swift`
- Modify: `Sources/PaletteHost/PaletteHost.swift`, `Sources/Context/Palette/ContextPalette/ContextSearchResults.swift`
- Modify: `Sources/Aesthetic/FrostedPopover.swift`, `Sources/Aesthetic/ModalScrim.swift`, `Sources/Aesthetic/NustoToggle.swift`, `Sources/Aesthetic/ToggleIcon.swift`, `Sources/Aesthetic/Modifiers/AlertDot.swift`
- Modify: `Sources/Pane/ContextPopover/CategoryList.swift`, `ContextPopoverContent.swift`, `EvictSuggestPanel.swift`, `ExpandAllToggle.swift`, `InventoryRow.swift`
- Modify: `Sources/Pane/ModelSwitcher/EffortPopoverContent.swift`, `ModelOptions.swift`, `ModelPopoverContent.swift`
- Modify: `Sources/Pane/Subagent/SubagentBadge.swift`, `SubagentPopoverContent.swift`, `SubagentRow.swift`
- Modify: `Sources/Pane/PaneTreeView.swift`, `PaneFooterBar.swift`, `PaneProgressLine.swift`, `SplitDividerOverlay.swift`, `PaneSearchOverlay.swift`, `PaneExitedBar.swift`, `PaneCopyModeOverlay.swift`, `BranchChip.swift`, `BranchIconShape.swift`, `PaneCloseHint.swift`, `UndoCloseToast.swift`, `FooterToastBar.swift`, `CopiedToast.swift`
- Modify: `Sources/Workspace/EmptyWorkspaceView.swift`, `Sources/Workspace/WorkspaceCloseConfirmPanel.swift`, `Sources/Quota/UI/QuotaInstallModal.swift`
- Modify: `Sources/Browser/BrowserBindingButton.swift`, `OwnerSwatch.swift`, `BrowserContextMenu.swift`, `Sources/Browser/BrowserChrome/BrowserFooterBar.swift`, `NavigationButtons.swift`, `URLRow.swift`
- Test: `Tests/AppTests/SecondarySurfaceRoutingTests.swift`
- Test: `Tests/AestheticTests/DeepGlassCoverageTests.swift`

- [ ] **Step 1: Write surface routing tests**

Test every concrete descriptor in legacy and Deep Glass mode: exactly one injected factory executes, keyboard dismissal/focus routing remains, and the separately-hosted Quota panel receives the main process mode.

- [ ] **Step 2: Convert each group using shared primitives**

Keep state machines and action closures unchanged. Replace custom HUD borders/fonts/backgrounds with shared materials, semantic colors, 8–12 pt continuous corners, 160–220 ms transitions, and Reduce Motion fallbacks. Running/attention/stale/error retain symbol or text labels, never color alone.

- [ ] **Step 3: Verify Remote attention-domain isolation**

`RemoteStatusPresentation.needsAttention` and Remote error badges remain titlebar/Remote-local. They do not enter `SidebarStatusReducer`. Viewing or typing through Remote never calls local attention acknowledgement.

- [ ] **Step 4: Run focused and full UI tests**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/DeepGlassCoverageTests -only-testing:nustoTests/SecondarySurfaceRoutingTests -only-testing:nustoTests/RemoteStatusPresentationTests -only-testing:nustoTests/QuotaResponsiveLayoutTests test`

Expected: PASS and all concrete descriptor IDs covered; the high-level groups are only organizational labels.

- [ ] **Step 5: Commit secondary conversion**

```bash
git add Sources/Aesthetic Sources/Pane Sources/Browser Sources/Quota/UI/QuotaBarView.swift Sources/Quota/UI/QuotaInstallModal.swift Sources/Remote/UI/RemoteStatusButton.swift Sources/Update/UI/UpdateStatusButton.swift Sources/PaletteHost/PaletteHost.swift Sources/Workspace/EmptyWorkspaceView.swift Sources/Workspace/WorkspaceCloseConfirmPanel.swift Tests/AestheticTests/DeepGlassCoverageTests.swift Tests/AppTests/SecondarySurfaceRoutingTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "feat: complete Deep Glass secondary surfaces"
```

### Task 5: Browser lifecycle and closed-registry verification

**Files:**
- Modify: `Sources/Browser/BrowserRegistry.swift`
- Test: `Tests/AppTests/BrowserRegistryLifecycleTests.swift`
- Modify: `docs/smoke-test.md`

- [ ] **Step 1: Add explicit registry count/release tests**

For Pane/cascade close, assert the registry retains the exact `WKWebView` during the five-second undo quarantine and Undo restores identical object identity; assert finalization or replacement by the next close releases it. Tab/Workspace close has no undo and releases immediately. Live panes keep identical `WKWebView` identity across workspace/tab switches.

- [ ] **Step 2: Run browser tests**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/BrowserRegistryLifecycleTests -only-testing:nustoTests/BrowserVerbsImplTests test`

Expected: PASS after any missing disposal path is corrected; no test serializes/recreates a live web view.

- [ ] **Step 3: Run five measured rounds per profile**

For 1, 2, and 4 panes, create the profile, close all, explicitly wait for/trigger undo finalization, verify registry zero, settle 60 seconds, and sample Nusto plus associated WebContent. Fit a linear regression to five stabilized samples.

Expected: slope at or below 1 MB per round for each profile.

- [ ] **Step 4: Commit browser verification**

```bash
git add Sources/Browser/BrowserRegistry.swift Tests/AppTests/BrowserRegistryLifecycleTests.swift docs/smoke-test.md nusto.xcodeproj/project.pbxproj
git commit -m "test: verify browser lifecycle stability"
```

### Task 6: One-way cutover and final release gate

**Gate:** Begin only when program-index prerequisite evidence exists and `surfaceBackend` is `existing-occlusion` or `ghostty-fork`.

**Files:**
- Delete: `Sources/App/NustoFeatureFlags.swift`
- Modify: all root injection/branch sites to make Deep Glass unconditional.
- Delete: legacy-only aesthetic/view files after `rg` proves no references.
- Create: `docs/superpowers/evidence/2026-07-11-nusto-ui-coverage.json`
- Modify: `docs/smoke-test.md`

- [ ] **Step 1: Collapse every root to one tree**

Remove the hidden default, `NustoVisualMode`, environment key, legacy branches, and test-only dual-mode routing. Do not flip a permanent Boolean. Preserve user appearance settings that still control opacity/reduce motion; remove only the v1/v2 selection mechanism.

- [ ] **Step 2: Prove legacy chrome is unreachable**

Run:

```bash
rg -n 'nustoVisualMode|NustoVisualMode|developer\.deepGlassUI|\.legacy|ScanLines|CornerBrackets|LetterformTag|WorkspaceTabBarSpot|WorkspaceTabBarSkirt|LetterSpacing\.' Sources
```

Expected: no flag/legacy-root references and no banned chrome references. A checked allowlist documents any content-semantic `Palette`/`Typography` usage that remains; delete files with no non-legacy consumer, without deleting terminal profile code or unrelated functionality.

- [ ] **Step 3: Run all automated tests and Release build**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Profile -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
```

Expected: TEST SUCCEEDED and unsigned optimized BUILD SUCCEEDED. The actual signed Release package remains a separate release-pipeline gate requiring the configured certificate/server URL; a signing failure is not misreported as a UI compile failure.

- [ ] **Step 4: Rerun the final performance matrix on redesigned UI**

Run Surface warm-ten/idle/switching, Remote-on, Browser 1/2/4, and Atlas 300-node profiles. Expected: every frozen budget passes; UI work has not reintroduced broad observation or double mounting.

- [ ] **Step 5: Run manual visual/accessibility matrix**

Verify complex/light desktop backgrounds; Reduce Transparency; Increase Contrast; Reduce Motion; system accent; IME/preedit; secure input; selection/copy; links/drag-drop; multi-display scale; every manifest surface; macOS 13 and current macOS. Run the full performance gate on Apple Silicon; run Intel build/functional smoke and record performance when hardware is available. Record blur request diagnostics and screenshots; visually missing desktop blur with Reduce Transparency off fails.

- [ ] **Step 6: Store coverage evidence**

```json
{
  "surfaceBackend": "existing-occlusion",
  "manifestSurfaceCount": 20,
  "legacyRootReferences": 0,
  "automatedTests": "pass",
  "releaseBuild": "pass",
  "performanceMatrix": "pass",
  "accessibilityMatrix": "pass",
  "deepGlassManualQA": "pass"
}
```

Use the backend recorded by Gate 2. Any failure keeps the release blocked.

- [ ] **Step 7: Commit cutover**

```bash
git add Sources/App Sources/Aesthetic Sources/Atlas Sources/Browser Sources/Context Sources/Pane Sources/Quota Sources/Remote Sources/Settings Sources/Sidebar Sources/Update Sources/Window Sources/Workspace Tests docs/smoke-test.md docs/superpowers/evidence/2026-07-11-nusto-ui-coverage.json nusto.xcodeproj/project.pbxproj
git commit -m "feat: cut over Nusto to Deep Glass"
```
