# Resizable Pane Split — Task 9 Status (2026-05-08)

Branch: `master`
Plan: `docs/superpowers/plans/2026-05-08-resizable-pane-split.md`
Spec: `docs/superpowers/specs/2026-05-08-resizable-pane-split-design.md`

Commit range covered (Tasks 1-8): `6ea0305..463f12b` — 10 commits.

```
463f12b feat(app): wire drag-end ratio commit + saveState
add92e9 feat(pane): PaneTreeView delegates .split rendering to SplitNodeView
371c6ee docs(pane): refresh SplitNodeView class comment
cdd9a9b feat(pane): SplitNodeView wires drag, double-tap, hover
d0812bd fix(pane): SplitDividerOverlay uses Palette.cyan, comments cursor leak
b9d9922 feat(pane): SplitDividerOverlay — 1px line + 8pt hit area + cyan glow
97bdade feat(pane): SplitNodeView skeleton + clamp helper
125e877 feat(workspace): WorkspaceController.setSplitRatio wrapper
74fd84c feat(pane): PaneTree.setSplitRatio mutator
df82c52 feat(pane): PaneNode.split gains stable id
```

## Verified end-to-end

- **Build:** `xcodebuild -scheme nusto -configuration Debug -destination 'generic/platform=macOS' build` → BUILD SUCCEEDED.
- **Tests:** `xcodebuild -scheme nusto -destination 'platform=macOS' test` → 590/590 passed in 2.287s (10.333s wall clock including setup). Up from the 542 baseline noted in `docs/superpowers/notes/2026-05-08-web-browser-pane-status.md` — the +48 reflect new `PaneTreeTests` (split id, setSplitRatio), `WorkspaceControllerTests` (setSplitRatio wrapper), and `SplitClampTests` (pure clamp coverage) added in Tasks 1-4.
- **Warnings:** only the pre-existing repo-level "Validate Release Server Base URL" run-script warning. The AppIntents metadata stub warning noted in the prior baseline did not surface this run; no new warnings introduced by Tasks 1-8.

## Smoke-tested only (NOT executed in this run — pending human verification)

The Task 9.3 manual smoke checklist (10 items, requires interactive `Nusto.app`) was **not** run by this automated pass. The runtime here cannot drive AppKit / observe a divider visually, so the following items remain unverified:

1. Single-pane workspace shows no divider.
2. ⌘D split-right shows a 1px hairline; cursor + faint cyan glow on hover.
3. Drag-right behavior: glow intensifies, panes resize continuously, ghostty reflows live.
4. 100pt clamp during drag — divider sticks at the floor.
5. Release behavior — glow fades to hover-strength; cursor stays ↔ inside hit area.
6. Double-click resets to 0.5.
7. Mixed vertical + horizontal splits each draggable independently.
8. Quit & relaunch persists each ratio.
9. **Regression check** — sidebar / quota bar do not tick during drag (drag state stays in local `@State`).
10. Window < 200pt — divider visible, drag is a no-op.

Item 9 is the highest-priority human check: model coverage in unit tests confirms the model-side `setSplitRatio` is only called on drag-end (Task 6 commit `cdd9a9b`), but the `@Published` no-republish guarantee for the drag-while-moving path is a runtime property of SwiftUI's view tree and cannot be asserted from XCTest. Watch the sidebar pane list and Quota Bar during a drag; both must stay still.

## Pre-existing flakes (carried over from prior baseline)

- `WorkspacePersistenceTests.testPersistence_returnsEmpty_whenFileMissing` — slow-disk flake; passed today.
- `HeartbeatControllerTests` — timing-dependent; passed today.

If they flake on a future run with no other failures, accept and move on.

## What this verification pass did not do

- Did not launch `Nusto.app` (no GUI smoke).
- Did not push to remote.
- Did not record video / screenshots of the divider behavior.

## Plan checkbox state after this pass

Tasks 1-8 implementation steps complete (commits above). Task 9 automated steps (9.1, 9.2, 9.4, 9.5) complete with this commit. Task 9.3 (10-item manual smoke) remains the only unchecked work — pending the user.
