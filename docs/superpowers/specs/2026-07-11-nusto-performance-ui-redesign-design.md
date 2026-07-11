# Nusto Performance and Full UI Redesign

**Date:** 2026-07-11

**Status:** Approved; written-spec review complete; implementation planning authorized

**Scope:** Performance architecture plus a one-release UI cutover across the entire app

**Audience:** Implementation planner, reviewers, and release owner

## 1. Summary

Nusto will keep its current product model and capabilities while changing two foundations:

1. Reduce lag, idle work, memory growth, and leaked update artifacts without sacrificing terminal sessions, scrollback, browser state, Memory Atlas output, Remote freshness, or the translucent glass effect.
2. Replace the current HUD-heavy visual language with a native macOS-oriented **Focus + Overview / Deep Glass** system across the main window and every secondary surface.

The redesign ships as one complete user-facing cutover. Engineering proceeds through sequential feasibility and verification gates so an unproven Ghostty lifecycle assumption cannot spread through the UI implementation.

## 2. Current facts

### 2.1 Product model

The persisted hierarchy remains:

```text
Workspace (user-defined business or task group)
  └─ WorkspaceTab (work unit)
       └─ PaneTree
            └─ Pane (terminal or browser surface)
```

- `Workspace` is not a repository. It owns a name, tabs, and an active tab (`Sources/Workspace/Workspace.swift`).
- `WorkspaceTab` owns an independent `PaneTree` (`Sources/Workspace/WorkspaceTab.swift`).
- Repository, worktree, branch, cwd, and AI kind are contextual attributes derived from panes or their live processes. They are not additional persisted hierarchy levels.
- The user's current data demonstrates the intended semantics: a group such as `24S-万豪` contains tabs that point at different repositories and worktrees.

### 2.2 Sidebar problems

The current sidebar alternates between two and three visible levels:

- A single-tab workspace hides the tab row and appears as `Workspace → Pane`.
- A multi-tab workspace appears as `Workspace → Tab → active Tab's Panes`.

This causes four separate visual signals to compete:

- global active workspace;
- each workspace's locally active tab;
- active tab in the top tab strip;
- focused pane.

Persisted tab names can disappear entirely when the workspace has one tab. Paths are head-truncated and displayed without repository/worktree context, which makes rows such as `...riott-frontend` difficult to identify.

### 2.3 Terminal lifecycle constraint

The current runtime does **not** have a separate headless terminal session abstraction:

- `TerminalSurface` owns the Ghostty C surface and its child PTY.
- The Ghostty surface also owns scrollback and renders into the host view's `CAMetalLayer`.
- Freeing the surface kills the PTY and loses scrollback.
- `PaneTerminalRegistry` strongly retains `GhosttyTerminalView` so sessions survive SwiftUI unmount/remount.

The bundled Ghostty API exposes `ghostty_surface_set_occlusion`, but it does not expose an API that is documented to release renderer resources while preserving the PTY and scrollback. Whether occlusion releases significant IOSurface memory is an explicit feasibility question, not an assumed capability.

### 2.4 Browser lifecycle constraint

`BrowserRegistry` strongly retains `WKWebView`. A WebKit page's navigation, form, JavaScript, and WebContent state cannot be reliably serialized and rebuilt without visible loss. The redesign must keep the `WKWebView` instance alive unless a future, separately proven browser lifecycle is introduced.

### 2.5 Measured resource evidence

On the current 1.0.20 build, a diagnostic run with five realized terminal surfaces showed:

- physical footprint: about 624 MB;
- peak footprint: about 829 MB;
- IOSurface plus owned unmapped graphics: about 403 MB.

This indicates that graphics/surface lifetime is the first memory question. It does not prove that Swift heap work is irrelevant, and it does not prove that occlusion will release those graphics allocations.

The local update directory also contains about 842 MB of stale downloads and staging data. This is disk growth, not RAM usage, but it confirms an independent cleanup lifecycle defect.

## 3. Confirmed product decisions

1. Workspace remains a user-defined business/task grouping, not a repository.
2. Sidebar layout is **Focus + Overview**:
   - upper region: workspace overview with aggregate status;
   - lower region: every tab in the current workspace;
   - panes appear only when the selected tab contains multiple panes.
3. Inactive workspaces display aggregate task counts, running counts, and attention/error signals, but do not expand their tabs.
4. Visual direction is **Deep Glass**:
   - thick, dark translucency;
   - visible desktop color transmission;
   - stable text contrast;
   - no global scan-line/HUD treatment.
5. User-visible session behavior must be lossless:
   - background commands and AI agents continue running;
   - PTY identity and scrollback remain intact;
   - pane layout, browser state, selection, and input behavior are preserved;
   - renderer internals may pause or change only if the user-visible result is preserved.
6. Terminal benchmark targets:
   - initial Nusto main-process physical-footprint target of 350 MB; Gate 0 may approve one evidence-backed recalibration before Gate 1 from at least three warm-ten runs, with the median footprint, `vmmap`/Instruments category breakdown, hardware/OS/build identity, and a written rationale; no single-region subtraction or automatic formula can change the target; after that written decision, the approved target becomes the hard gate everywhere in this spec;
   - idle CPU at or below 2% in the defined default profile;
   - workspace/tab restoration p95 at or below 150 ms;
   - no monotonic footprint growth across repeated switching.
7. The full app changes in one user-facing release. There is no long-lived partial theme or user-facing v1/v2 toggle. An internal, developer-only flag (compile-time or hidden default) is permitted so redesign work can merge to the mainline incrementally and stay dark until cutover; it must never be user-visible and must ship disabled until the cutover release. The flag is resolved once per process and injected into every SwiftUI/AppKit root, including Settings and separately-hosted panels. Legacy and redesigned roots are mutually exclusive structural branches, never two mounted trees hidden by opacity. At cutover the hidden override and legacy branch are removed so the release has one unconditional UI.

## 4. Goals and non-goals

### 4.1 Goals

- Meet the agreed terminal performance targets before enabling or completing the surface-coupled UI cutover; shared tokens and independently testable non-surface UI may merge dark behind the internal flag.
- Preserve live terminal and browser behavior.
- Eliminate broad main-thread work where a background or incremental path exists.
- Stop update download/staging accumulation.
- Make the sidebar hierarchy readable with the user's real workspace data.
- Apply one coherent visual and interaction system to Main Shell, Atlas, Settings, Quota, Remote, Palette, modals, and popovers.
- Respect macOS accessibility settings and system accent behavior.

### 4.2 Non-goals

- Replacing Workspace with repository/worktree-first navigation.
- Adding tab groups, new orchestration features, or other unrelated product capabilities.
- Changing terminal profiles, shell commands, AI model behavior, Remote protocol semantics, or Atlas graph meaning.
- Serializing and recreating `WKWebView` as a memory optimization.
- Reducing Remote's one-second update contract or lowering Atlas graph quality to meet performance goals.
- Migrating or renaming existing workspace/tab data.

## 5. Performance architecture

### 5.1 Feasibility ladder

Performance work must proceed in this order.

#### Gate 0: baseline and measurement harness

Create a deterministic fixture with five workspaces and ten terminal tabs. Define two states:

- **cold-five:** the active tab of each workspace has been realized, matching current launch semantics;
- **warm-ten:** every tab has been visited at least once, ten terminal sessions remain live, and only one tab is visible.

Record:

- main-process `phys_footprint`;
- shell/AI child process memory separately;
- surface/registry counts;
- idle CPU;
- 100 mixed workspace/tab switch durations;
- Instruments and `vmmap` evidence.

Gate 0 runs use a fixed hardware/OS/build identity and at least three warm-ten samples. They record two separate switch signposts: selection to first correct frame, and selection to first accepted terminal input. Both endpoints are reported independently. Gate 0 also records and freezes an evidence-backed Remote-on CPU budget for the five-session profile before Remote optimization begins; the one-second freshness and 100 ms main-thread-stall limits are fixed product constraints, not recalibrated budgets.

#### Gate 1: existing occlusion API spike

Add only a small Swift wrapper for `ghostty_surface_set_occlusion` and a proposed `SurfaceVisibilityCoordinator` that maps current visibility to occlusion state.

The spike must preserve current semantics:

- the active tab of each workspace is still realized on cold launch;
- other tabs are realized on first visit;
- registry entries remain live after first visit;
- no surface is freed during an ordinary switch.

Measure whether occlusion reduces draw work, CPU, and IOSurface memory. Also measure workspace/tab switch latency with occlusion enabled: if `setOcclusion(false)` re-realizes released renderer resources, that cost lands on the 150 ms p95 switch budget, and the memory-versus-latency tension must be quantified at this gate rather than discovered in the §9.1 switch matrix. Both selection-to-first-correct-frame and selection-to-first-accepted-input p95 must remain at or below 150 ms.

Gate 1 is also a functional gate. While an occluded terminal produces continuous output, its PID/TTY, grid, scrollback, selection and input state must remain intact, and Remote screen/text snapshots must continue to reflect that output within the existing one-second freshness contract. Passing memory and latency while returning stale Remote data is a Gate 1 failure.

Do not resize surfaces to `1×1`; that changes the terminal grid, triggers reflow, and violates the lossless requirement.

#### Gate 2: Surface lifecycle decision

Gate 2 always records one explicit backend decision:

- If the existing occlusion path passes the complete Gate 1 functional and performance matrix, approve it as the surface-lifecycle backend and skip fork implementation.
- If any Gate 1 hard condition fails, stop and design a narrow Ghostty fork API that can suspend/release renderer resources while preserving:

  - PTY and foreground PID;
  - scrollback contents and grid semantics;
  - selection;
  - IME/preedit state;
  - secure input state;
  - cwd/TTY routing;
  - remote text/screen snapshots.

The fork path must rerun the same Gate 1 functional and performance matrix. Gate 2 passes when either the existing occlusion backend or the fork backend passes that matrix. Do not continue to the surface-coupled UI cutover unless this decision gate passes. Failure returns to design discussion; it does not authorize killing sessions or discarding state.

### 5.2 Proposed visibility coordination

`SurfaceVisibilityCoordinator` is a proposed runtime component, not an existing capability. It owns only visibility intent:

```text
WorkspaceController activeId / activeTabId
  → SurfaceVisibilityCoordinator
      → terminal setOcclusion(true/false), refresh, focus
      → Nusto-owned browser observers pause/resume
```

It must not own session disposal. Disposal remains restricted to explicit close, restart, workspace close, and the existing Pane undo-finalization paths.

### 5.3 Background workload changes

#### Remote

Current Remote publishing performs session discovery and screen snapshot work every second. The redesign must:

- build the process snapshot/index once per publish tick, not once per pane;
- move process-tree indexing and text normalization off `MainActor`;
- cache and reuse the computed snapshot/normalized/serialized representation when session content is unchanged, while preserving the existing wire cadence and client-visible protocol semantics; an unchanged payload may be omitted from the wire only where the current protocol already tolerates omission, and this work does not authorize a protocol change (per §4.2);
- preserve the one-second visible update contract;
- record a separate Remote-on CPU and main-thread-stall profile.

Instrument process indexing, Ghostty text read/copy, normalization, serialization, and socket send separately before moving work. Ghostty text acquisition remains on `MainActor` unless a separate API proves otherwise; the main-thread requirement is a measured budget, not an assumption that every stage can move off actor isolation.

#### Memory Atlas

Current FSEvents coverage can turn unrelated `~/.claude` activity into a full refresh. The redesign must:

- filter paths to configured memory sources;
- debounce and single-flight refresh requests;
- cache content fingerprints and embeddings;
- recompute only changed nodes and affected edges where correctness permits;
- keep scanning, parsing, embeddings, similarity, and reference collection off the main actor;
- preserve the exact node/edge meaning and rendered graph quality.

#### Context

Current context stores have per-store one-second main-actor ticks, and transcript processing performs substantial parsing/token work in main-actor-owned scanners. The redesign must:

- replace per-store perpetual ticks with a shared time source or one-shot stale deadlines;
- parse immutable transcript/rollout deltas off the main actor;
- publish one reconciled delta per pane;
- preserve all currently displayed context data and history semantics.

#### Quota

Quota refresh must use targeted file events, modification metadata, and cached parsing rather than repeatedly enumerating/sorting all candidate rollout files when nothing changed.

#### Ghostty app wakeups

Main-queue Ghostty wakeups should be coalesced per run-loop turn so high-output surfaces do not enqueue redundant app ticks. Coalescing must not drop terminal output or input responsiveness.

#### SwiftUI observation

Views should observe the narrowest state owner that affects them. Broad `AppModel.objectWillChange` forwarding must not be the default path for high-frequency pane, status, and background updates.

### 5.4 Browser policy

- Keep `WKWebView` instances alive to preserve user-visible state.
- Pause only Nusto-owned observers and UI updates when a browser pane is invisible.
- Measure Nusto plus associated WebContent processes for 1, 2, and 4 browser panes.
- Verify that `BrowserRegistry` releases closed panes and that at least five create/close-all rounds per 1/2/4-pane profile do not produce monotonic stabilized growth.
- Do not use an absolute browser footprint target or require allocator caches to return to an arbitrary percentage immediately.

### 5.5 Update artifact cleanup

- Delete a downloaded archive after successful extraction/verification, and in failure cleanup paths where it is no longer needed.
- Remove obsolete staging version directories and installer scripts after a successful relaunch.
- On startup, clean stale Nusto update artifacts that cannot represent an active in-process update.
- Restrict every deletion to `~/Library/Application Support/Nusto/Updates`.
- Cleanup failure is nonfatal: log it, keep the app usable, and retry later.
- Every update attempt owns a durable manifest under the Updates root. The manifest records a transaction UUID, owner PID, target version, phase, archive path, staging path, installer-script path, and timestamps; phase changes are atomic replacements.
- Download, verification, staging, installation, and cleanup coordinate through one atomically-created lock directory under the Updates root. Its owner record includes PID plus process start identity so PID reuse cannot make a dead owner look live. A process that cannot prove and acquire ownership performs no startup deletion.
- A `ready` manifest remains active while its target version is newer than the running app; it is not stale merely because no download is in progress. An `installing` manifest identifies the helper process. The helper keeps the lock and backup until launching the replacement app succeeds, rolls back or preserves recovery state if launch fails, then removes bounded artifacts and releases the lock last.
- Startup cleanup may delete only a path named by a well-formed manifest, or a legacy artifact after proving that no other Nusto instance is running and no update lock/manifest ownership is ambiguous. It canonicalizes every candidate and proves containment below the Updates root before deletion.
- A crashed owner leaves a durable record. A contender may reclaim it only after validating the manifest and proving that the recorded PID plus process-start identity no longer names the owner/helper; concurrent reclaimers still compete through atomic lock-directory creation. PID lookup failure, malformed metadata, a live second instance, or any other ownership ambiguity means skip, never delete.

## 6. Sidebar and navigation design

### 6.1 Two-region layout

The sidebar contains two independently scrollable regions:

1. **Workspaces** uses intrinsic content height up to 45% of the sidebar viewport. It scrolls only when it exceeds that cap.
2. **Tasks · current workspace** fills the remaining height and lists every `WorkspaceTab`.

Pinned width keeps the current 200–420 point range. Floating overlay width keeps the current canonical width. `⌘B` retains the existing pinned/hover-overlay semantics.

The current ambiguous square pin control becomes an explicit SF Symbol pin/pin-slash control with clear tooltip and menu text. The behavior does not silently change into show/hide.

The existing Settings and Atlas quick actions remain in a fixed footer outside the two scroll regions. The Tasks header includes an explicit New Tab action. The top tab strip also retains tab switching and its existing New Tab affordance; it becomes visually neutral rather than being removed.

The task region always reserves enough height for its header and one task row. In a short window, the workspace region yields height first and becomes scrollable; the quick-action footer remains reachable and does not participate in the 45% calculation.

### 6.2 Workspace rows

Workspace rows show:

- workspace name;
- total tab count;
- distinct running-tab count when nonzero;
- attention/error indicator when needed.

The current workspace uses a thin context marker plus font weight, not a filled selection background. Background workspaces never display their locally active tab as selected.

Aggregation rules:

- a tab counts as running when any pane in its tree is busy;
- a multi-pane tab contributes at most one to the workspace running count;
- attention bubbles from pane to tab to workspace;
- stale detection is distinct from idle and error.

Status meanings and precedence are fixed:

- `running`: any pane in the tab is busy; a tab still contributes at most one running count;
- `attention`: unseen local completion/output requiring acknowledgement; visible-but-unfocused is still unseen;
- `error`: pane runtime progress reports error or a pane exits unsuccessfully;
- `stale`: the sidebar has a last trusted derived context value whose explicit refresh failed, or whose last success is older than 120 seconds while Nusto is active (twice the existing 60-second Git safety interval); app reactivation requests an immediate refresh before applying the age rule; stale Git/context metadata is not a runtime error and does not count as running;
- precedence is error, attention, running, stale, none; stale may bubble to task/workspace only when no stronger state is present;
- Remote connection/pairing errors stay in the Remote status domain and never bubble into workspace/task status.

### 6.3 Task rows

Every tab is always visible, including a workspace's only tab.

The primary title is always the persisted `WorkspaceTab.name`. Existing names such as `~` and `main` are not guessed, replaced, or migrated.

The secondary line is derived asynchronously and may contain:

- repository root leaf;
- worktree/branch context;
- terminal/browser/AI kind;
- pane count.

Derivation rules:

- single-pane tab: use that pane's live cwd, falling back to persisted cwd;
- multi-pane tab: use the focused pane for the task summary;
- pane child rows show their own context;
- missing context falls back to pane kind, never invented data;
- repository context is cached outside SwiftUI view bodies so rendering never runs Git commands.

### 6.4 Pane children

- A single-pane task has no pane child row.
- A multi-pane selected task can expand its panes in PaneTree left-to-right order.
- Pane children show type, concise context, focus, busy/attention/error, and browser host where applicable.
- Nonselected tasks remain collapsed.

### 6.5 Selection hierarchy

"One selection" applies per navigation scope, not globally:

- sidebar task: the sidebar's only strong filled selection;
- current workspace: thin context marker, no fill;
- top tab strip: neutral connected material, no cyan competition;
- focused pane: one-pixel focus border, no extra filled selection.

### 6.6 Existing behavior preserved

- workspace and tab switching shortcuts;
- workspace reordering;
- tab rename and close;
- pane focus and close;
- streaming-AI close confirmation;
- Pane close's existing five-second undo buffer;
- Tab close remains immediate after any required streaming confirmation; the design does not invent Tab undo;
- browser ownership and cascade-close rules.

## 7. Deep Glass visual system

### 7.1 Meaning of Deep Glass

Deep Glass is a Nusto product term, not an AppKit material name.

On macOS 13+ it is implemented using:

- the existing window-level CGS background blur for desktop pixels;
- a dark translucent window tint;
- semantic SwiftUI/AppKit materials for in-window sidebars, inspectors, popovers, and modals;
- semantic label, secondary-label, separator, and system accent colors.

The performance redesign must not remove this effect. On a supported OS, with Reduce Transparency disabled, loss of the expected desktop blur is a release blocker. When the user enables Reduce Transparency, the high-contrast opaque fallback is correct accessibility behavior, not a failure.

### 7.2 Typography

- Use the system UI font through `.system`, allowing localized fallback such as the system Chinese font.
- Use SF Mono/system monospaced font only for paths, branches, shortcuts, models, metrics, and terminal-adjacent technical values.
- Minimum main navigation text: 13 pt.
- Minimum secondary technical text: 11 pt.
- Remove global JetBrains Mono and exaggerated letter spacing from application chrome. Terminal font/profile remains unchanged.

### 7.3 Color and state

- System semantic colors are the base.
- Cyan is reserved for current task/focus and direct interactive emphasis.
- Claude/Codex brand colors are limited to agent identity.
- Running, attention, stale, and error always include a symbol or text label; color alone is insufficient.
- Respect system accent color where the control is expected to do so.

### 7.4 Geometry and motion

- Continuous corner radii in the 8–12 pt family.
- Fine semantic separators instead of repeated glowing borders.
- 160–220 ms transitions for state changes.
- Reduce Motion removes spatial movement and continuous decorative animation.
- Remove global scan lines, corner brackets, letterform tags, continuous glow, and complex tab skirts from chrome.
- Effective Reduce Motion is the logical OR of Nusto's preference and the macOS accessibility preference. Reduce Transparency and Increase Contrast are observed from the system and update every active UI root.

### 7.5 Surface coverage

- **Main Shell:** Focus + Overview sidebar, simpler tabs, pane focus, reduced footer.
- **Memory Atlas:** preserve Metal graph/content semantics; redesign toolbar, filters, detail, loading, and empty chrome.
- **Settings:** preserve the existing settings catalog, search routing, and pane behavior; replace the custom visual shell with a macOS 13-compatible `NavigationSplitView` and Form-style sections using the shared tokens.
- **Quota:** compact titlebar summary plus shared popover treatment.
- **Remote:** connection, device, authorization, stale, and error states use shared semantic presentation.
- **Palette, popovers, and modals:** shared thick material, geometry, shadow, focus ring, and keyboard behavior.

## 8. Interaction and error handling

### 8.1 Workspace switch

1. Update existing `activeId`.
2. Load that workspace's existing `activeTabId`.
3. Replace the lower sidebar region with all tabs from the target workspace.
4. Request visibility change for old and target surfaces.
5. Restore the target tab's existing `focusedPaneId`.

For an already realized terminal, the Gate 1 candidate is `setOcclusion(true)` on the old surface and `setOcclusion(false)` plus size/refresh/focus reconciliation on the target. A first-visited tab follows the current creation path and is then registered.

### 8.2 Attention

Current code clears attention when registry focus changes. The proposed behavior is stricter: clear an attention signal only after the corresponding Nusto main window is key and the pane is confirmed as that window's actual first responder. Focus evidence is window-scoped; `NSApp.isActive`, a shared model selection, or a Settings window becoming key is insufficient. Programmatic workspace/tab selection does not clear attention. A completion in a visible but unfocused split pane sets attention because the user has not acknowledged that pane.

Output viewed only through Remote does not clear local attention. Remote input injection also does not create local focus evidence. The signal clears on confirmed local focus as defined above. This is intended behavior, not a defect.

### 8.3 Renderer recovery failure

- Keep the session alive.
- Show a pane-local recovery view with Retry and diagnostics.
- Do not automatically restart, free, or replace the terminal surface.
- If the coordinator cannot prove which state is safe, preserve the old visible surface and report the switch failure.

### 8.4 Background-state failure

- Keep the last trusted value.
- Mark it stale with timestamp/context.
- Retry with bounded backoff.
- Never render an unknown state as idle.

### 8.5 Glass failure

- Reduce Transparency enabled: use the intended opaque accessibility fallback.
- Unexpected CGS blur failure on a supported configuration: record diagnostics and block release until fixed or the support boundary is explicitly revisited.
- Detection relies on manual QA across the §9.4 desktop-background matrix plus recorded window/material diagnostics; no reliable programmatic CGS blur probe is assumed to exist.

## 9. Verification

### 9.1 Performance matrix

| Scenario | Boundary | Pass condition |
|---|---|---|
| Terminal warm-ten | 10 visited live terminal sessions, one visible; Nusto main process is the hard metric and child processes are reported separately | physical footprint ≤ Gate 0-approved target (initially 350 MB) |
| Idle | Atlas closed; Remote at default configuration; settle 60 seconds, sample 60 seconds | mean CPU ≤ 2% |
| Mixed switching | at least five rounds; each round performs 100 workspace/tab switches, then settles 60 seconds; measure selection-to-first-correct-frame and selection-to-first-accepted-input separately | both p95 values ≤ 150 ms; no monotonic footprint growth |
| Remote on | 5 sessions, one-second publish, screen-replace mode | one-second freshness preserved; no main-thread stall over 100 ms; mean CPU ≤ the Gate 0-approved Remote-on budget; stage timings reported separately |
| Browser 1/2/4 | Nusto plus associated WebContent; for each pane-count profile, at least five rounds of create/close-all followed by a 60-second settle | registry returns to zero for closed panes; stabilized memory does not grow monotonically per round |
| Atlas 300 nodes | first scan, incremental event, and interactive graph measured separately | no main-thread stall over 100 ms; node/edge result semantics unchanged |

**Monotonic-growth criterion.** A switching round is 100 mixed switches plus a 60-second settle. A browser round is create the profile's pane count, close all of them, verify registry release, then settle 60 seconds. Run at least five rounds and sample stabilized physical footprint after every round. The check fails if the linear-regression slope exceeds 1 MB per round. This makes the criterion reproducible instead of a judgment call.

### 9.2 Automated tests

- status aggregation by distinct tab;
- stale/idle/error separation;
- workspace/tab/pane selection reducers;
- visibility-coordinator intent and failure behavior;
- registry disposal on Pane, Tab, Workspace, browser, and undo finalization paths;
- targeted update cleanup with path-boundary protection;
- Atlas fingerprint/incremental correctness;
- Remote process-index reuse and output-delta decisions;
- Context shared clock/stale deadlines;
- Quota modification-cache decisions.

### 9.3 Instrumented integration tests

- PID/TTY stability across switching;
- scrollback hash before/after occlusion and repeated switches;
- surface count and physical footprint;
- switch signposts and p95 calculation;
- Remote-on main-thread profile;
- browser process-tree and registry lifecycle;
- Atlas scan and interaction profile.

### 9.4 Manual smoke tests

- IME/preedit and candidate window;
- selection/copy, secure input, drag/drop, and command-click links;
- multi-display scale changes;
- complex and light desktop backgrounds;
- Reduce Transparency, Increase Contrast, Reduce Motion, and system accent changes;
- every UI surface in the coverage list;
- macOS 13 minimum supported behavior and current macOS behavior;
- Apple Silicon full performance gate; Intel build and functional smoke, with performance data when hardware is available.

## 10. Rollout and release gates

### 10.1 Engineering order

The numbered list is the dependency spine for the final cutover, not a globally serial work schedule.

1. Baseline instrumentation.
2. Occlusion spike.
3. Conditional Ghostty fork gate.
4. Background workload changes.
5. Shared UI tokens/components.
6. Main and secondary surface cutover behind the internal flag.
7. Full automated, instrumented, manual, and release verification.

The Ghostty gates (steps 2–3) constrain only surface-lifecycle integration and user-visible UI activation. Background workload changes (§5.3) and update artifact cleanup (§5.5) are independent of the occlusion outcome, deliver value regardless of the Gate 2 decision, and may proceed in parallel with steps 1–3. Shared tokens and non-surface UI work may also merge dark behind the internal flag after their own tests pass, but surface-coupled integration and the cutover remain blocked until Gate 2 records approval of either the existing occlusion backend or the fork backend. A Gate 2 failure returns the surface-lifecycle question to design discussion; it does not block or roll back independent merged work.

### 10.2 User-visible rollout

- One complete release, no partial-theme rollout.
- During dark development the developer-only flag selects exactly one root tree and remains disabled in ordinary Release builds. The cutover commit removes the override and legacy structural branch; it does not merely flip a permanent default.
- No `workspaces.json` migration.
- Workspace, tab, pane IDs, names, and pane trees remain unchanged.
- Existing settings remain where their semantics still apply.
- Terminal appearance/profile remains unchanged.

### 10.3 Release blockers

- PTY, scrollback, IME, selection, secure input, or browser-state regression.
- Failure of the Gate 0-approved footprint target, the 2% idle-CPU target, either 150 ms switch endpoint, or the Gate 0-approved Remote-on CPU/100 ms stall/one-second freshness budgets.
- Unexpected Deep Glass desktop-blur failure on a supported configuration with Reduce Transparency disabled.
- Missing redesigned coverage for any listed main/secondary UI surface.
- Accessibility regression.
- Update artifacts continue to accumulate after the cleanup paths run.

## 11. Completion definition

The project is complete only when all of the following are true:

- persisted user organization and names are intact;
- live sessions and user-visible terminal/browser state are intact;
- performance gates pass with stored evidence;
- Deep Glass remains available and accessible;
- every listed interface uses the new system coherently;
- background state is correct, incremental, and failure-aware;
- update disk growth is stopped;
- the full regression matrix passes.

If any condition fails, the release does not proceed.
