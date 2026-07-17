# Nusto D5 Isolated App Evidence Mode

**Date:** 2026-07-14
**Status:** Approved; written-spec review complete; implementation authorized
**Scope:** D5 manual evidence only
**Audience:** Implementer, reviewers, and release owner

## 1. Decision

Add a separately compiled, developer-only App evidence mode for the remaining D5
manual matrix. It runs real Nusto application processes and production update
components inside a repository-local temporary domain, while excluding normal UI,
background services, user defaults, the installed Nusto application, and the real
Application Support Updates directory.

The mode exists only when the app is built with the explicit compilation condition
`D5_EVIDENCE_HARNESS`. Ordinary Debug, Profile, and Release builds do not compile the
harness entry point or honor its environment variables. There is no user-visible
v1/v2 or evidence-mode switch.

## 2. Goals

- Produce repeatable evidence for:
  - two app processes contending for one update transaction;
  - owner termination during download;
  - owner termination during staging;
  - strict-valid versus ambiguous legacy artifacts;
  - one successful install and the final managed residual-byte count.
- Exercise the production coordinator, store, startup recovery, legacy sweeper,
  finalizer, installer script, lock-retirement command, and process identities.
- Bind evidence to a clean implementation commit and the exact built executable.
- Fail before launch or mutation if isolation cannot be proven.
- Leave no mounted volumes, helper processes, app processes, or temporary run roots.

## 3. Non-goals

- No product feature, settings control, or normal developer preference.
- No access to `~/Library/Application Support/Nusto/Updates`.
- No replacement, launch, inspection, or cleanup of `/Applications/Nusto.app`.
- No public protocol, update-server, or release-channel change.
- No attempt to make the evidence harness available in Release builds.
- No relaxation of D5 ownership, identity, path, or ambiguity rules.

## 4. Activation and isolation contract

The evidence runner builds to `.build/d5-evidence` with:

- `SWIFT_ACTIVE_COMPILATION_CONDITIONS += D5_EVIDENCE_HARNESS`;
- `PRODUCT_BUNDLE_IDENTIFIER=com.nusto.app.d5-evidence`;
- a dedicated DerivedData directory;
- the current clean `HEAD` recorded before build.

Each app process requires the complete environment tuple:

- `NUSTO_D5_EVIDENCE_MODE=1`;
- `NUSTO_D5_EVIDENCE_RUN_ID=<UUID>`;
- `NUSTO_D5_EVIDENCE_ROOT=<canonical run root>`;
- `NUSTO_D5_EVIDENCE_SCENARIO=<closed enum>`;
- `NUSTO_D5_EVIDENCE_ROLE=<closed enum>`;
- `NUSTO_D5_EVIDENCE_OUTPUT=<canonical per-process result>`;
- optional scenario-specific start/continue gate paths below the same run root.

Resolution is all-or-nothing. An incomplete tuple, invalid UUID, unknown enum, symlink,
non-canonical path, path outside `.build/d5-evidence/runs/<run-id>`, wrong bundle ID,
missing run marker, marker/run-ID mismatch, or non-owned root terminates the evidence
process before update infrastructure is constructed.

The runner exclusively creates the run root and a no-follow regular marker containing
the run ID. Cleanup refuses to remove any directory unless the canonical location and
marker still match. It never falls back to the default Application Support directory.

## 5. App bootstrap boundary

When the compile condition and complete configuration are present:

1. `AppBootstrap` uses persistence, settings, and update directories below the run
   root; background services and automatic user-default writes are disabled.
2. `LiveUpdateEnvironment` receives the isolated Updates root. Default construction in
   non-harness builds remains unchanged.
3. `AppDelegate` does not install menus, services, monitors, prompts, status-line or
   hook installers, maintenance scheduling, or windows. It starts exactly one scenario
   task, writes a result atomically, and terminates.
4. The process still runs as the separately identified Nusto app and publishes its
   real PID plus process-start identity.

The harness configuration is resolved before `AppModel` can construct a live update
environment, preventing an evidence launch from even opening the real Updates root.

## 6. Components

### 6.1 Evidence configuration

A strict value type parses and validates the compile-time/environment contract. Tests
cover every missing field, malformed component, symlink, escape, marker mismatch,
ordinary bundle ID, and non-harness build behavior.

### 6.2 App evidence harness

The harness dispatches a closed scenario/role pair. It uses production update objects
with deterministic local collaborators only where a controllable download, staging
pause, relaunch executable, or instance result is required. Test collaborators do not
replace ownership, journaling, finalization, recovery, or installation logic.

### 6.3 Evidence driver

`scripts/perf/nusto_d5_update_evidence.sh`:

- requires a clean tracked worktree;
- records `HEAD`, builds the isolated app, and hashes its executable;
- creates one marked run root per scenario;
- launches roles, waits for atomic gate/result files, and applies bounded timeouts;
- sends termination only to PIDs whose process-start identity matches the role result;
- validates every scenario result and the final evidence schema;
- removes only marker-proven run roots after processes and helpers exit;
- writes the tracked evidence file atomically only after the complete matrix passes.

Any failed scenario retains its repo-local artifacts for diagnosis and does not change
the tracked evidence from `pending` to `pass`.

## 7. Scenario matrix

### 7.1 Dual-instance transaction

The driver launches two isolated app processes with the same root, version, and SHA.
The first role holds its acquired lease at a gate while the second contends. Evidence
requires exactly one newly owned transaction, one non-owner result, one canonical
transaction ID, and no second manifest-owned transaction root.

### 7.2 Owner termination during download

The owner acquires through the production controller/coordinator path, publishes exact
artifact ownership, enters downloading, writes a deterministic partial payload, and
stops at a gate. The driver verifies PID/start identity and terminates it. A recovery
app process runs production startup recovery. Evidence requires that only recorded
in-root ownership is consumed and that unrelated sentinels remain byte-for-byte.

### 7.3 Owner termination during staging

The owner completes the local download fixture, enters staging, publishes the staging
ownership and deterministic partial staged content, then stops at a gate. After an
identity-checked termination, startup recovery must consume only manifest-owned paths
and preserve unrelated sentinels.

### 7.4 Legacy valid-versus-ambiguous sweep

The driver seeds, below the isolated root only, strict old valid names and ambiguous
controls covering age, name, symlink, nesting, and identity cases. Exactly one isolated
app instance runs the production legacy sweeper. Evidence records the accepted set,
preserved ambiguous set, one-time marker, and zero ambiguous deletions.

### 7.5 Successful temporary install

The scenario creates current and staged copies of the isolated evidence app below the
run root. It uses the production coordinator and installer script flow. The current app
URL is injected as the temporary copy; lock retirement runs through the evidence app
executable; relaunch is injected as `/usr/bin/true`. No path may resolve to `/Applications`
or the user Application Support directory.

After the helper and retirement command exit, startup recovery completes any durable
post-install window. The driver measures every managed archive, staging root, installer
script, canonical/retired/candidate lock, finalization journal, legacy journal, and
quarantine. Successful-install residual bytes must equal zero. Registration-gap
artifacts remain excluded exactly as specified by D5.

## 8. Evidence schema and commit binding

The existing update evidence gains measured fields without fabricating a self-reference:

- `buildCommit`: the clean implementation commit built by the runner;
- `executableSHA256` and isolated bundle ID;
- per-scenario app PIDs/start identities, transaction counts, dispositions, and
  preserved-sentinel hashes;
- `dualInstanceTransactions: 1`;
- owner-termination and legacy-sweep results;
- `successfulInstallResidualBytes: 0` plus classified path counts;
- `manualEvidence.status: "pass"` and the runner command/timestamp;
- explicit isolation assertions for root, bundle ID, current/staged app paths, and
  injected relaunch executable.

The evidence is committed after the implementation commit, so `buildCommit` is a real
ancestor of the evidence commit. The program validator continues to reject missing,
stale, dirty, or non-ancestor evidence.

## 9. Failure and cleanup behavior

- Configuration ambiguity exits nonzero before update construction.
- Timeouts never guess a PID; termination requires recorded PID/start identity.
- The driver does not use `killall`, bundle-wide termination, or broad filesystem
  cleanup.
- A failed run leaves its marked repo-local root and logs for inspection.
- A successful run proves all owned processes/helpers exited, removes each marked run
  root, and verifies no evidence bundle process or mounted image remains.
- Tracked evidence remains `pending` until all scenarios and isolation assertions pass.

## 10. Verification

Automated tests must cover configuration closure, bootstrap isolation, ordinary-build
inertness, scenario state machines, atomic result publication, exact process identity,
safe cleanup refusal, and evidence validation. Each failure-path test asserts the real
default Updates directory is neither selected nor constructed.

The final run must include:

- the focused harness tests;
- D1-D5 Update shard;
- launch/performance tests;
- Debug build and the separately conditioned evidence build;
- the complete isolated five-scenario runner;
- evidence validator fixtures and the real update-evidence checks;
- diff, warning, process, mount, temporary-root, and tracked-worktree audits;
- independent specification and quality review.

D5 is marked complete only after the implementation reviews pass, the isolated runner
records all required evidence against an ancestor build commit, residual bytes are zero,
and the tracked worktree contains only the intentional evidence commit.
