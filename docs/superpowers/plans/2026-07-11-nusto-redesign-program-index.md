# Nusto Performance and Deep Glass Redesign Program Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Coordinate the independently shippable performance work and the single user-visible Deep Glass cutover without letting the Ghostty feasibility gate block unrelated improvements.

**Architecture:** Work is split into six plans with explicit dependencies. Surface lifecycle is a decision gate; Remote, local data pipelines, and updater hygiene merge independently; UI work stays dark behind a Debug-only flag until the final plan removes the old path and makes the redesign unconditional.

**Tech Stack:** Swift 5.10, SwiftUI/AppKit, GhosttyKit, WebKit, XCTest, OSLog signposts, Xcode 26.4, macOS 13+

## Global Constraints

- Preserve terminal PTY identity, scrollback, grid, selection, IME/preedit, secure input, cwd/TTY routing, and Remote snapshots.
- Preserve live `WKWebView` instances; do not serialize/recreate them for memory savings.
- Initial warm-ten main-process target is 350 MB; only Gate 0 may approve one evidence-backed recalibration from at least three runs.
- Idle CPU is at most 2%; both switch endpoints have p95 at most 150 ms; monotonic-growth slope is at most 1 MB per round over at least five rounds.
- Remote keeps its one-second cadence and existing wire semantics.
- Deep Glass keeps desktop blur unless Reduce Transparency is enabled.
- No user-visible theme toggle and no persisted workspace migration.
- After creating, deleting, or moving any Swift/test file, run `./scripts/regenerate-xcodeproj.sh` before the first `xcodebuild`; stage only that task's files plus `nusto.xcodeproj/project.pbxproj`.

---

## Plan set and dependency contract

| Order | Plan | May merge before Gate 2? | Blocks final cutover? |
|---|---|---:|---:|
| A | `2026-07-11-nusto-surface-lifecycle-gates.md` | Gate harness and spike only | Yes: must record an approved backend |
| B | `2026-07-11-nusto-remote-performance.md` | Yes | Yes: its own budgets must pass |
| C | `2026-07-11-nusto-local-data-pipelines.md` | Yes | Yes: Atlas/Context/Quota tests and profiles must pass |
| D | `2026-07-11-nusto-update-hygiene.md` | Yes | Yes: ownership and cleanup matrix must pass |
| E | `2026-07-11-nusto-main-shell-deep-glass.md` | Tokens and non-surface UI only, dark | Yes: feature-complete behind flag |
| F | `2026-07-11-nusto-secondary-ui-cutover.md` | Secondary surfaces may merge dark | Final integration and release gate |

## Spec coverage audit

| Spec area | Plan coverage |
|---|---|
| §3 targets, Gate 0/1/2, §9.1 matrix | A: isolated Profile harness, external composited-frame probe, two switch endpoints, Remote fake workload, validated evidence |
| §5.3 Remote/Atlas/Context/Quota | B and C: one process index, raw/normalized cache with prune, filtered single-flight Atlas, richer transcript deltas, targeted Quota result enum, Ghostty wakeup coalescer |
| §5.5 update cleanup | D: manifest + atomic lock publication/swap, ready resume, helper handoff, rollback-preserving cleanup, legacy sweeper |
| §6–§8 main shell, sidebar, attention, accessibility | E: immutable flag, shared policy/tokens, Focus + Overview reducers, narrow observation, actual window-scoped focus; F: secondary surfaces and browser lifecycle |
| §9.2–§9.4 verification and §10 rollout | A/F: automated/instrumented/manual matrices, concrete surface descriptors, evidence validator, one-way flag/legacy removal |

## Integration rules

- [ ] **Step 1: Prepare an isolated execution worktree**

Run:

```bash
git status --short
git worktree list --porcelain
git show-ref --verify --quiet refs/heads/codex/nusto-performance-deep-glass || git branch codex/nusto-performance-deep-glass HEAD
```

Expected: existing changes are identified and preserved. Use `superpowers:using-git-worktrees` to create or safely reuse a worktree for `codex/nusto-performance-deep-glass`; do not switch a dirty checkout or reuse a branch already owned by another worktree.

- [ ] **Step 2: Execute A, B, C, D, and the dark portion of E as independent task streams**

Use fresh subagents per task. Never let a Gate 2 failure revert commits from B, C, or D. E may merge only files that are unreachable in Release and do not alter surface lifecycle.

- [ ] **Step 3: Record the Gate 2 decision**

The evidence document must contain exactly one of:

```text
surfaceBackend: existing-occlusion
surfaceBackend: ghostty-fork
surfaceBackend: rejected
```

Only the first two values unlock surface-coupled tasks in E and all activation tasks in F.

- [ ] **Step 4: Execute F only after validated prerequisite evidence passes**

Required evidence files:

```text
docs/superpowers/evidence/2026-07-11-nusto-gate-0.json
docs/superpowers/evidence/2026-07-11-nusto-surface-gates.json
docs/superpowers/evidence/2026-07-11-nusto-remote-profile.json
docs/superpowers/evidence/2026-07-11-nusto-local-pipelines-profile.json
docs/superpowers/evidence/2026-07-11-nusto-update-cleanup.json
```

Create `scripts/perf/validate_nusto_program_evidence.sh` in Plan A. It must parse the JSON, require matching schema/build commit, require `surfaceBackend` to be `existing-occlusion` or `ghostty-fork`, compare every numeric hard gate with its frozen target, and exit nonzero for `rejected`, missing, stale, or failing evidence. Run it before Plan F; file existence alone never unlocks cutover. A rejected surface path can become `ghostty-fork` only through an approved fork spec plus a separate implementation plan that reruns the complete Gate 1 schema.

- [ ] **Step 5: Commit the coordinated plan checkpoint**

```bash
git add docs/superpowers/plans docs/superpowers/specs/2026-07-11-nusto-performance-ui-redesign-design.md
git commit -m "docs: plan nusto performance and Deep Glass rollout"
```

Expected: one documentation-only commit; no source files changed.
