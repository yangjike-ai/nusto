#!/bin/zsh
set -euo pipefail

source_repo="$(cd "$(dirname "$0")/../../.." && pwd)"
driver="$source_repo/scripts/perf/nusto_d5_update_evidence.sh"
fixture_parent="$(mktemp -d)"
fixture_parent="$(cd "$fixture_parent" && pwd -P)"
trap 'rm -rf "$fixture_parent"' EXIT

fail() {
  print -u2 -- "$*"
  exit 1
}

new_fixture() {
  fixture_repo="$fixture_parent/repo-$RANDOM-$RANDOM"
  mkdir -p "$fixture_repo/scripts/perf" "$fixture_repo/docs/superpowers/evidence"
  git -C "$fixture_repo" init -q
  git -C "$fixture_repo" config user.email d5-fixture@nusto.invalid
  git -C "$fixture_repo" config user.name "D5 Fixture"
  print 'fixture' >"$fixture_repo/tracked.txt"
  cat >"$fixture_repo/docs/superpowers/evidence/update.json" <<'JSON'
{"schemaVersion":1,"buildCommit":null,"pathBoundaryTests":"pass","crashRecovery":"pass","readyPreservation":"pass","quarantinePayloadPreservation":"pass","ambiguousFinalizationSkips":"pass","ambiguousOwnershipDeletes":0,"registrationGapResidualsExcludedFromSuccessfulInstallEvidence":true,"automatedEvidence":{"focusedStartupRecoveryTests":{"passed":1,"failed":0},"updateShardTests":{"passed":1,"failed":0},"launchMaintenanceAndPerformanceTests":{"passed":1,"failed":0},"debugBuild":"pass","temporaryRootsOnly":true,"programEvidenceValidatorFixtures":"pass"},"fullTestSession":{"status":"pass","d5AndUpdateFailures":0,"reason":"synthetic fixture"},"dualInstanceTransactions":{"status":"pending"},"successfulInstallResidualBytes":{"status":"pending"},"manualEvidence":{"status":"pending"}}
JSON
  git -C "$fixture_repo" add tracked.txt docs/superpowers/evidence/update.json
  git -C "$fixture_repo" commit -qm fixture
  fixture_commit="$(git -C "$fixture_repo" rev-parse HEAD)"

  allowed_root="$fixture_repo/.build/d5-evidence"
  app="$allowed_root/DerivedData/Build/Products/Debug/Nusto.app"
  executable="$app/Contents/MacOS/Nusto"
  mkdir -p "$app/Contents/MacOS" "$allowed_root/runs"
  cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.nusto.app.d5-evidence</string></dict></plist>
PLIST
  print '#!/bin/zsh' >"$executable"
  print 'exit 0' >>"$executable"
  chmod +x "$executable"

  matrix="$allowed_root/driver-fixture"
  mkdir -p "$matrix"
  print -n -- "$fixture_commit" >"$matrix/.nusto-d5-driver-root"
  create_matrix
  evidence="$fixture_repo/docs/superpowers/evidence/update.json"
  original_evidence="$(shasum -a 256 "$evidence" | awk '{print $1}')"
}

scenario_root() {
  print -- "$allowed_root/runs/$1"
}

write_result() {
  local run_id="$1" scenario="$2" role="$3" pid="$4" disposition="$5"
  local transaction_id="$6" phase="$7" output="$8" target_json="$9"
  local root="$(scenario_root "$run_id")"
  local start_gate=null continue_gate=null
  if [[ "$role" == owner ]]; then
    start_gate="\"$root/Gates/owner-start\""
  fi
  if [[ "$scenario" == dualInstance && "$role" == owner ]]; then
    continue_gate="\"$root/Gates/owner-continue\""
  fi
  jq -n \
    --arg runID "$run_id" --arg scenario "$scenario" --arg role "$role" \
    --arg root "$root" --arg output "$output" --arg executable "$executable" \
    --arg disposition "$disposition" --arg transactionID "$transaction_id" \
    --arg phase "$phase" --argjson pid "$pid" --argjson startGate "$start_gate" \
    --argjson continueGate "$continue_gate" --argjson target "$target_json" '
      {
        schemaVersion: 1, runID: $runID, scenario: $scenario, role: $role,
        configuration: {
          runRoot: $root, updatesRoot: ($root + "/Updates"),
          workspaceRoot: ($root + "/Workspace"), settingsRoot: ($root + "/Settings"),
          output: $output, startGate: $startGate, continueGate: $continueGate
        },
        app: {bundleIdentifier:"com.nusto.app.d5-evidence", executablePath:$executable,
          processIdentity:{pid:$pid,startSeconds:1700000000,startMicroseconds:$pid}},
        status:"success", transactionID:$transactionID, targetProcessIdentity:$target,
        helperProcessIdentity:null, helperExitStatus:null,
        brokerProcessIdentity:null, brokerExitStatus:null,
        observedPhase:$phase, transactionCount:1, finalizedObjects:null,
        disposition:$disposition, acceptedNames:null, preservedNames:null,
        legacyMarkerIdentity:null, ambiguousDeletionCount:null, sentinelSHA256:{}, residuals:{},
        isolation:{rootValidated:true,bundleIdentifierValidated:true,updatesRootIsolated:true,
          defaultUpdatesResolverUnused:true,applicationsDirectoryUntouched:true,
          userApplicationSupportUntouched:true,currentAppBelowRunRoot:false,
          stagedAppBelowRunRoot:false,relaunchExecutableInjected:false}, error:null
      }' >"$output"
}

write_runtime() {
  local output="$1" pid="$2" exit_status="$3" helper_status="$4"
  jq -n --argjson pid "$pid" --argjson status "$exit_status" \
    '{launchedProcessIdentity:{pid:$pid,startSeconds:1700000000,startMicroseconds:$pid},exitStatus:$status,timedOut:false}' \
    >"${output%.json}.runtime.json"
  jq -n --argjson pid "$pid" \
    '{launchedProcessIdentity:{pid:$pid,startSeconds:1700000000,startMicroseconds:$pid}}' \
    >"${output%.json}.launch.json"
  : >"${output%.json}.stdout.log"
  : >"${output%.json}.stderr.log"
}

create_root() {
  local run_id="$1" scenario="$2"
  local root="$(scenario_root "$run_id")"
  mkdir -m 700 -p "$root"/{Updates,Workspace,Settings,Output,Gates}
  print -n -- "$run_id" >"$root/.nusto-d5-evidence-root"
  chmod 600 "$root/.nusto-d5-evidence-root"
  jq -n --arg runID "$run_id" --arg scenario "$scenario" --arg root "$root" \
    '{runID:$runID,scenario:$scenario,runRoot:$root}' >"$matrix/$scenario.json"
}

create_matrix() {
  local dual=11111111-1111-4111-8111-111111111111
  local download=22222222-2222-4222-8222-222222222222
  local staging=33333333-3333-4333-8333-333333333333
  local legacy=44444444-4444-4444-8444-444444444444
  local install=55555555-5555-4555-8555-555555555555
  local tx_dual=AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA
  local tx_download=BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB
  local tx_staging=CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC
  local tx_install=DDDDDDDD-DDDD-4DDD-8DDD-DDDDDDDDDDDD
  local owner_identity

  create_root "$dual" dualInstance
  local root owner contender terminator recovery sweep install_result
  root="$(scenario_root "$dual")"
  owner="$root/Output/owner.json"
  contender="$root/Output/contender.json"
  write_result "$dual" dualInstance owner 101 transactionOwner "$tx_dual" downloading "$owner" null
  write_result "$dual" dualInstance contender 102 busy "$tx_dual" downloading "$contender" null
  write_runtime "$owner" 101 0 null
  write_runtime "$contender" 102 0 null

  create_root "$download" interruptedDownload
  root="$(scenario_root "$download")"
  owner="$root/Output/owner.json"
  terminator="$root/Output/terminator.json"
  recovery="$root/Output/recovery.json"
  write_result "$download" interruptedDownload owner 201 transactionOwner "$tx_download" downloading "$owner" null
  owner_identity='{"pid":201,"startSeconds":1700000000,"startMicroseconds":201}'
  write_result "$download" interruptedDownload terminator 202 terminated "$tx_download" downloading "$terminator" "$owner_identity"
  write_result "$download" interruptedDownload recovery 203 recovered "$tx_download" downloading "$recovery" "$owner_identity"
  local sentinels='{"workspace/sentinel.bin":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","settings/sentinel.bin":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","updates/unowned/sentinel.bin":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"}'
  jq --argjson sentinels "$sentinels" '.sentinelSHA256=$sentinels' "$owner" >"$owner.tmp" && mv "$owner.tmp" "$owner"
  jq --argjson sentinels "$sentinels" '.sentinelSHA256=$sentinels | .finalizedObjects=2' "$recovery" >"$recovery.tmp" && mv "$recovery.tmp" "$recovery"
  write_runtime "$owner" 201 137 null
  write_runtime "$terminator" 202 0 null
  write_runtime "$recovery" 203 0 null

  create_root "$staging" interruptedStaging
  root="$(scenario_root "$staging")"
  owner="$root/Output/owner.json"; terminator="$root/Output/terminator.json"; recovery="$root/Output/recovery.json"
  write_result "$staging" interruptedStaging owner 301 transactionOwner "$tx_staging" staging "$owner" null
  owner_identity='{"pid":301,"startSeconds":1700000000,"startMicroseconds":301}'
  write_result "$staging" interruptedStaging terminator 302 terminated "$tx_staging" staging "$terminator" "$owner_identity"
  write_result "$staging" interruptedStaging recovery 303 recovered "$tx_staging" staging "$recovery" "$owner_identity"
  jq --argjson sentinels "$sentinels" '.sentinelSHA256=$sentinels' "$owner" >"$owner.tmp" && mv "$owner.tmp" "$owner"
  jq --argjson sentinels "$sentinels" '.sentinelSHA256=$sentinels | .finalizedObjects=2' "$recovery" >"$recovery.tmp" && mv "$recovery.tmp" "$recovery"
  write_runtime "$owner" 301 137 null
  write_runtime "$terminator" 302 0 null
  write_runtime "$recovery" 303 0 null

  create_root "$legacy" legacySweep
  root="$(scenario_root "$legacy")"
  sweep="$root/Output/sweep.json"
  write_result "$legacy" legacySweep sweep 401 swept null null "$sweep" null
  jq '.transactionID=null | .observedPhase=null | .transactionCount=null |
      .finalizedObjects=3 |
      .acceptedNames=["Downloads/A9913505-DCD1-47CE-A70A-D6A92D96E913","Staging/2.3.4","Staging/install-2.3.4.zsh"] |
      .preservedNames=["Downloads/B9913505-DCD1-47CE-A70A-D6A92D96E913","Downloads/E9913505-DCD1-47CE-A70A-D6A92D96E913","Downloads/F9913505-DCD1-47CE-A70A-D6A92D96E913","Downloads/d9913505-dcd1-47ce-a70a-d6a92d96e913","Downloads/nested","Staging/8.9.0","Staging/install-9.10.11.zsh","Staging/install-release.zsh","Staging/release-latest"] |
      .legacyMarkerIdentity={device:1,inode:2} | .ambiguousDeletionCount=0 |
      .sentinelSHA256=(.preservedNames | map({key:.,value:"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"}) | from_entries)' \
      "$sweep" >"$sweep.tmp" && mv "$sweep.tmp" "$sweep"
  write_runtime "$sweep" 401 0 null

  create_root "$install" successfulInstall
  root="$(scenario_root "$install")"
  install_result="$root/Output/install.json"
  local dummy_identity='{"pid":987653,"startSeconds":1700000001,"startMicroseconds":2}'
  write_result "$install" successfulInstall install 501 installed "$tx_install" installing "$install_result" "$dummy_identity"
  jq '.finalizedObjects=1 |
      .helperProcessIdentity={pid:987654,startSeconds:1700000001,startMicroseconds:1} |
      .helperExitStatus=0 |
      .brokerProcessIdentity={pid:987655,startSeconds:1700000001,startMicroseconds:3} |
      .brokerExitStatus=0 |
      .residuals={archive:{count:0,bytes:0},staging:{count:0,bytes:0},installerScript:{count:0,bytes:0},canonicalLock:{count:0,bytes:0},retiredLock:{count:0,bytes:0},candidateLock:{count:0,bytes:0},finalizationJournal:{count:0,bytes:0},legacyJournal:{count:0,bytes:0},quarantine:{count:0,bytes:0}} |
      .isolation.currentAppBelowRunRoot=true | .isolation.stagedAppBelowRunRoot=true |
      .isolation.relaunchExecutableInjected=true' "$install_result" >"$install_result.tmp" && mv "$install_result.tmp" "$install_result"
  write_runtime "$install_result" 501 0 0
}

run_driver() {
  local -a environment=(
    "NUSTO_D5_TEST_MODE=1"
    "NUSTO_D5_TEST_REPO_ROOT=$fixture_repo"
    "NUSTO_D5_TEST_MATRIX_ROOT=$matrix"
    "NUSTO_D5_TEST_APP=$app"
    "NUSTO_D5_TEST_BUILD_COMMIT=${NUSTO_D5_TEST_BUILD_COMMIT_VALUE:-$fixture_commit}"
  )
  [[ "${NUSTO_D5_TEST_MUTATE_BEFORE_CLEANUP:-0}" == 1 ]] \
    && environment+=("NUSTO_D5_TEST_MUTATE_MARKER_BEFORE_CLEANUP=1")
  [[ "${NUSTO_D5_TEST_SWAP_RUNS_PARENT:-0}" == 1 ]] \
    && environment+=("NUSTO_D5_TEST_SWAP_RUNS_BEFORE_CLEANUP=1")
  [[ -z "${NUSTO_D5_TEST_CHILD_MODE_VALUE:-}" ]] || environment+=(
    "NUSTO_D5_TEST_CHILD_MODE=$NUSTO_D5_TEST_CHILD_MODE_VALUE"
    "NUSTO_D5_TEST_CHILD_PID_FILE=$matrix/synthetic-child.pid"
  )
  [[ "${NUSTO_D5_TEST_CORRUPT_TEMP_VALUE:-0}" == 1 ]] \
    && environment+=("NUSTO_D5_TEST_CORRUPT_TEMP_EVIDENCE=1")
  [[ "${NUSTO_D5_TEST_FAIL_PUBLISH_VALUE:-0}" == 1 ]] \
    && environment+=("NUSTO_D5_TEST_FAIL_ATOMIC_PUBLISH=1")
  [[ -z "${NUSTO_D5_TEST_STATE_DRIFT_VALUE:-}" ]] \
    || environment+=("NUSTO_D5_TEST_STATE_DRIFT=$NUSTO_D5_TEST_STATE_DRIFT_VALUE")
  [[ "${NUSTO_D5_TEST_ENUMERATION_FAILURE_VALUE:-0}" == 1 ]] \
    && environment+=("NUSTO_D5_TEST_DESCENDANT_ENUMERATION_FAILURE=1")
  [[ "${NUSTO_D5_TEST_SNAPSHOT_RACE_VALUE:-0}" == 1 ]] \
    && environment+=("NUSTO_D5_TEST_DESCENDANT_SNAPSHOT_GATE=$matrix/synthetic-child.pid.first-snapshot")
  [[ "${NUSTO_D5_TEST_REPLACE_PUBLISHED_VALUE:-0}" == 1 ]] \
    && environment+=("NUSTO_D5_TEST_REPLACE_EVIDENCE_AFTER_PUBLISH=1")
  [[ "${NUSTO_D5_TEST_SWAP_BACKUP_VALUE:-0}" == 1 ]] \
    && environment+=("NUSTO_D5_TEST_SWAP_BACKUP_AFTER_PUBLISH=1")
  [[ -z "${NUSTO_D5_TEST_FAIL_RENAME_AT_VALUE:-}" ]] \
    || environment+=("NUSTO_D5_TEST_FAIL_CLEANUP_RENAME_AT=$NUSTO_D5_TEST_FAIL_RENAME_AT_VALUE")
  [[ -z "${NUSTO_D5_TEST_FAIL_CLEANUP_AUDIT_AT_VALUE:-}" ]] \
    || environment+=("NUSTO_D5_TEST_FAIL_CLEANUP_AUDIT_AT=$NUSTO_D5_TEST_FAIL_CLEANUP_AUDIT_AT_VALUE")
  env "${environment[@]}" "$driver" "$evidence"
}

expect_rejected() {
  local label="$1"
  set +e
  run_driver >"$fixture_repo/last-driver.stdout.log" 2>"$fixture_repo/last-driver.stderr.log"
  local exit_code=$?
  set -e
  if [[ "$exit_code" == 0 ]]; then
    fail "expected driver rejection: $label"
  fi
  [[ "$(shasum -a 256 "$evidence" | awk '{print $1}')" == "$original_evidence" ]] \
    || fail "failed run changed evidence: $label"
}

expect_driver_role_rejected() {
  local label="$1"
  set +e
  run_driver >"$fixture_repo/last-driver.stdout.log" 2>"$fixture_repo/last-driver.stderr.log"
  local exit_code=$?
  set -e
  [[ "$exit_code" != 0 ]] || fail "expected driver role rejection: $label"
  [[ "$(shasum -a 256 "$evidence" | awk '{print $1}')" == "$original_evidence" ]] \
    || fail "driver role rejection changed evidence: $label"
  grep -q 'invalid role result:' "$fixture_repo/last-driver.stderr.log" \
    || fail "fractional raw field reached the final validator: $label"
}

expect_rejected_with_evidence_drift() {
  local label="$1"
  set +e
  run_driver >"$fixture_repo/last-driver.stdout.log" 2>"$fixture_repo/last-driver.stderr.log"
  local exit_code=$?
  set -e
  [[ "$exit_code" != 0 ]] || fail "expected driver rejection: $label"
  if [[ "$(shasum -a 256 "$evidence" | awk '{print $1}')" == "$original_evidence" ]]; then
    cat "$fixture_repo/last-driver.stderr.log" >&2
    fail "drift seam did not change evidence: $label"
  fi
  grep -q 'external D5 evidence drift' "$evidence" \
    || fail "failed run overwrote external evidence drift: $label"
}

assert_all_marked_roots_present() {
  local run_id root
  for run_id in \
    11111111-1111-4111-8111-111111111111 \
    22222222-2222-4222-8222-222222222222 \
    33333333-3333-4333-8333-333333333333 \
    44444444-4444-4444-8444-444444444444 \
    55555555-5555-4555-8555-555555555555; do
    root="$(scenario_root "$run_id")"
    [[ -d "$root" && ! -L "$root" \
      && -f "$root/.nusto-d5-evidence-root" \
      && "$(<"$root/.nusto-d5-evidence-root")" == "$run_id" ]] \
      || fail "marked run root was not restored: $run_id"
  done
  [[ -d "$matrix" && ! -L "$matrix" ]] || fail "driver matrix was not restored"
}

run_late_descendant_fixture() {
  new_fixture
  cat >"$executable" <<'CHILD'
#!/bin/zsh
zmodload zsh/datetime
print -n -- $$ >"$NUSTO_D5_TEST_CHILD_PID_FILE"
deadline=$(( EPOCHREALTIME + 3 ))
while (( EPOCHREALTIME < deadline )); do
  [[ -f "$NUSTO_D5_TEST_CHILD_PID_FILE.first-snapshot" ]] && break
done
[[ -f "$NUSTO_D5_TEST_CHILD_PID_FILE.first-snapshot" ]] || exit 71
/bin/zsh -c 'trap "" TERM; print -n -- $$ >"$1"; kill -STOP $$' child \
  "$NUSTO_D5_TEST_CHILD_PID_FILE.late-grandchild" &
deadline=$(( EPOCHREALTIME + 1 ))
while (( EPOCHREALTIME < deadline )); do
  [[ -f "$NUSTO_D5_TEST_CHILD_PID_FILE.late-grandchild" ]] && break
done
print -n ready >"$NUSTO_D5_TEST_CHILD_PID_FILE.race-ready"
trap '' TERM
kill -STOP $$
CHILD
  chmod +x "$executable"
  NUSTO_D5_TEST_CHILD_MODE_VALUE=timeout
  NUSTO_D5_TEST_SNAPSHOT_RACE_VALUE=1
  expect_rejected "grandchild created after first descendant snapshot"
  unset NUSTO_D5_TEST_CHILD_MODE_VALUE NUSTO_D5_TEST_SNAPSHOT_RACE_VALUE
  if [[ ! -f "$matrix/synthetic-child.pid.late-grandchild" ]]; then
    cat "$fixture_repo/last-driver.stderr.log" >&2
    fail "late-grandchild race seam was not exercised"
  fi
  late_grandchild_pid="$(<"$matrix/synthetic-child.pid.late-grandchild")"
  ! ps -p "$late_grandchild_pid" >/dev/null 2>&1 \
    || fail "late grandchild escaped fixed-point cleanup"
  assert_all_marked_roots_present
}

run_enumeration_failure_fixture() {
  new_fixture
  cat >"$executable" <<'CHILD'
#!/bin/zsh
print -n -- $$ >"$NUSTO_D5_TEST_CHILD_PID_FILE"
trap '' TERM
kill -STOP $$
CHILD
  chmod +x "$executable"
  NUSTO_D5_TEST_CHILD_MODE_VALUE=timeout
  NUSTO_D5_TEST_ENUMERATION_FAILURE_VALUE=1
  expect_rejected "descendant enumeration failure is fail-closed"
  unset NUSTO_D5_TEST_CHILD_MODE_VALUE NUSTO_D5_TEST_ENUMERATION_FAILURE_VALUE
  grep -q 'descendant enumeration failed closed' "$fixture_repo/last-driver.stderr.log" \
    || fail "enumeration failure seam was ignored"
  child_pid="$(jq -er '.launchedProcessIdentity.pid' "$matrix/synthetic-child.launch.json")"
  ! ps -p "$child_pid" >/dev/null 2>&1 || fail "enumeration failure left the direct child alive"
  assert_all_marked_roots_present
}

run_concurrent_published_replacement_fixture() {
  new_fixture
  NUSTO_D5_TEST_MUTATE_BEFORE_CLEANUP=1
  NUSTO_D5_TEST_REPLACE_PUBLISHED_VALUE=1
  set +e
  run_driver >"$fixture_repo/last-driver.stdout.log" 2>"$fixture_repo/last-driver.stderr.log"
  local exit_code=$?
  set -e
  unset NUSTO_D5_TEST_MUTATE_BEFORE_CLEANUP NUSTO_D5_TEST_REPLACE_PUBLISHED_VALUE
  [[ "$exit_code" != 0 ]] || fail "concurrent published evidence replacement was accepted"
  jq -e '.concurrentD5Evidence == true' "$evidence" >/dev/null \
    || fail "rollback overwrote concurrent evidence replacement"
  grep -q 'published evidence CAS mismatch' "$fixture_repo/last-driver.stderr.log" \
    || fail "concurrent evidence replacement was not diagnosed"
  assert_all_marked_roots_present
}

run_concurrent_backup_swap_fixture() {
  new_fixture
  NUSTO_D5_TEST_MUTATE_BEFORE_CLEANUP=1
  NUSTO_D5_TEST_SWAP_BACKUP_VALUE=1
  set +e
  run_driver >"$fixture_repo/last-driver.stdout.log" 2>"$fixture_repo/last-driver.stderr.log"
  local exit_code=$?
  set -e
  unset NUSTO_D5_TEST_MUTATE_BEFORE_CLEANUP NUSTO_D5_TEST_SWAP_BACKUP_VALUE
  [[ "$exit_code" != 0 ]] || fail "concurrent evidence backup swap was accepted"
  [[ -f "$matrix/concurrent-backup.path" ]] || fail "backup swap seam was ignored"
  backup_swap_path="$(<"$matrix/concurrent-backup.path")"
  [[ -f "$backup_swap_path" && "$(<"$backup_swap_path")" == concurrent-backup ]] \
    || fail "rollback consumed or removed concurrent backup replacement"
  [[ "$(shasum -a 256 "$evidence" | awk '{print $1}')" != "$original_evidence" ]] \
    || fail "untrusted backup swap unexpectedly restored original evidence"
  jq -e '.manualEvidence.status == "pass"' "$evidence" >/dev/null \
    || fail "backup CAS failure damaged published evidence"
  grep -q 'evidence backup CAS mismatch' "$fixture_repo/last-driver.stderr.log" \
    || fail "concurrent backup replacement was not diagnosed"
  assert_all_marked_roots_present
}

run_cleanup_rename_failure_fixture() {
  new_fixture
  NUSTO_D5_TEST_FAIL_RENAME_AT_VALUE=3
  expect_rejected "third transactional cleanup rename failure"
  unset NUSTO_D5_TEST_FAIL_RENAME_AT_VALUE
  assert_all_marked_roots_present
}

run_cleanup_audit_failure_fixture() {
  new_fixture
  NUSTO_D5_TEST_FAIL_CLEANUP_AUDIT_AT_VALUE=4
  expect_rejected "fourth transactional cleanup audit failure"
  unset NUSTO_D5_TEST_FAIL_CLEANUP_AUDIT_AT_VALUE
  assert_all_marked_roots_present
}

run_stable_runs_parent_swap_fixture() {
  new_fixture
  NUSTO_D5_TEST_SWAP_RUNS_PARENT=1
  run_driver >/dev/null
  unset NUSTO_D5_TEST_SWAP_RUNS_PARENT
  [[ -z "$(find "$allowed_root/runs" -mindepth 1 -maxdepth 1 -print -quit)" ]] \
    || fail "stable-cwd cleanup failed after runs parent swap"
}

run_fractional_raw_identity_fixture() {
  new_fixture
  local sweep="$(scenario_root 44444444-4444-4444-8444-444444444444)/Output/sweep.json"
  local runtime="${sweep%.json}.runtime.json" launch="${sweep%.json}.launch.json"
  jq '.app.processIdentity.startMicroseconds=401.5' "$sweep" >"$sweep.tmp" && mv "$sweep.tmp" "$sweep"
  jq '.launchedProcessIdentity.startMicroseconds=401.5' "$runtime" >"$runtime.tmp" && mv "$runtime.tmp" "$runtime"
  jq '.launchedProcessIdentity.startMicroseconds=401.5' "$launch" >"$launch.tmp" && mv "$launch.tmp" "$launch"
  expect_driver_role_rejected "fractional raw app process identity"
}

run_fractional_raw_count_fixture() {
  new_fixture
  local recovery="$(scenario_root 22222222-2222-4222-8222-222222222222)/Output/recovery.json"
  jq '.finalizedObjects=2.5' "$recovery" >"$recovery.tmp" && mv "$recovery.tmp" "$recovery"
  expect_rejected "fractional raw finalized object count"
}

if [[ -n "${NUSTO_D5_REVIEW_RED_CASE:-}" ]]; then
  case "$NUSTO_D5_REVIEW_RED_CASE" in
    late-descendant) run_late_descendant_fixture ;;
    enumeration-failure) run_enumeration_failure_fixture ;;
    published-replacement) run_concurrent_published_replacement_fixture ;;
    backup-swap) run_concurrent_backup_swap_fixture ;;
    cleanup-rename) run_cleanup_rename_failure_fixture ;;
    cleanup-audit) run_cleanup_audit_failure_fixture ;;
    fractional-identity) run_fractional_raw_identity_fixture ;;
    fractional-count) run_fractional_raw_count_fixture ;;
    stable-swap) run_stable_runs_parent_swap_fixture ;;
    *) fail "unknown review RED case" ;;
  esac
  print "nusto_d5_update_evidence review fixture passed: $NUSTO_D5_REVIEW_RED_CASE"
  exit 0
fi

run_fractional_raw_identity_fixture
run_fractional_raw_count_fixture

new_fixture
print changed >>"$fixture_repo/tracked.txt"
expect_rejected "dirty tracked tree"

new_fixture
set +e
NUSTO_D5_TEST_REPO_ROOT="$fixture_repo" "$driver" "$evidence" >/dev/null 2>&1
real_mode_seam_exit=$?
set -e
[[ "$real_mode_seam_exit" != 0 ]] || fail "real mode accepted a synthetic seam input"

new_fixture
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.nusto.app' "$app/Contents/Info.plist"
expect_rejected "wrong bundle ID"

new_fixture
outside="$fixture_repo/outside/Nusto.app"
mkdir -p "$(dirname "$outside")"
cp -R "$app" "$outside"
app="$outside"
expect_rejected "app outside conditioned DerivedData root"

new_fixture
rm "$(scenario_root 11111111-1111-4111-8111-111111111111)/.nusto-d5-evidence-root"
expect_rejected "missing marker"

new_fixture
print -n WRONG >"$(scenario_root 11111111-1111-4111-8111-111111111111)/.nusto-d5-evidence-root"
expect_rejected "mismatched marker"

new_fixture
terminator="$(scenario_root 22222222-2222-4222-8222-222222222222)/Output/terminator.json"
jq '.targetProcessIdentity.startMicroseconds=999' "$terminator" >"$terminator.tmp" && mv "$terminator.tmp" "$terminator"
expect_rejected "PID reuse / start identity mismatch"

new_fixture
rm "$(scenario_root 33333333-3333-4333-8333-333333333333)/Output/recovery.json"
expect_rejected "missing role result"

new_fixture
runtime="$(scenario_root 44444444-4444-4444-8444-444444444444)/Output/sweep.runtime.json"
jq '.timedOut=true' "$runtime" >"$runtime.tmp" && mv "$runtime.tmp" "$runtime"
expect_rejected "timeout"

new_fixture
owner="$(scenario_root 11111111-1111-4111-8111-111111111111)/Output/owner.json"
jq 'del(.targetProcessIdentity)' "$owner" >"$owner.tmp" && mv "$owner.tmp" "$owner"
expect_rejected "missing role target process identity field"

new_fixture
runtime="$(scenario_root 44444444-4444-4444-8444-444444444444)/Output/sweep.runtime.json"
jq '.unexpected=true' "$runtime" >"$runtime.tmp" && mv "$runtime.tmp" "$runtime"
expect_rejected "extra role runtime field"

new_fixture
runtime="$(scenario_root 44444444-4444-4444-8444-444444444444)/Output/sweep.runtime.json"
jq '.launchedProcessIdentity.startMicroseconds=999' "$runtime" >"$runtime.tmp" && mv "$runtime.tmp" "$runtime"
expect_rejected "mismatched role runtime identity"

new_fixture
install_result="$(scenario_root 55555555-5555-4555-8555-555555555555)/Output/install.json"
jq '.helperExitStatus=9' "$install_result" >"$install_result.tmp" && mv "$install_result.tmp" "$install_result"
expect_rejected "nonzero helper"

new_fixture
install_result="$(scenario_root 55555555-5555-4555-8555-555555555555)/Output/install.json"
jq '.brokerExitStatus=9' "$install_result" >"$install_result.tmp" && mv "$install_result.tmp" "$install_result"
expect_rejected "nonzero broker"

new_fixture
install_result="$(scenario_root 55555555-5555-4555-8555-555555555555)/Output/install.json"
jq 'del(.brokerProcessIdentity)' "$install_result" >"$install_result.tmp" && mv "$install_result.tmp" "$install_result"
expect_rejected "missing broker result key"

new_fixture
owner="$(scenario_root 11111111-1111-4111-8111-111111111111)/Output/owner.json"
jq '.brokerProcessIdentity={pid:999999,startSeconds:1700000001,startMicroseconds:4} | .brokerExitStatus=0' \
  "$owner" >"$owner.tmp" && mv "$owner.tmp" "$owner"
expect_rejected "broker evidence outside successful install"

new_fixture
install_result="$(scenario_root 55555555-5555-4555-8555-555555555555)/Output/install.json"
jq '.residuals.archive={count:1,bytes:17}' "$install_result" >"$install_result.tmp" && mv "$install_result.tmp" "$install_result"
expect_rejected "residual bytes"

new_fixture
recovery="$(scenario_root 22222222-2222-4222-8222-222222222222)/Output/recovery.json"
jq '.sentinelSHA256["workspace/sentinel.bin"]="eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"' "$recovery" >"$recovery.tmp" && mv "$recovery.tmp" "$recovery"
expect_rejected "sentinel drift"

new_fixture
NUSTO_D5_TEST_BUILD_COMMIT_VALUE=0000000000000000000000000000000000000000
expect_rejected "stale/non-ancestor build commit"
unset NUSTO_D5_TEST_BUILD_COMMIT_VALUE

new_fixture
NUSTO_D5_TEST_STATE_DRIFT_VALUE=head-first
expect_rejected "running HEAD drift before first recheck"
unset NUSTO_D5_TEST_STATE_DRIFT_VALUE
[[ -d "$(scenario_root 11111111-1111-4111-8111-111111111111)" && -d "$matrix" ]] \
  || fail "first state recheck removed diagnostics"

new_fixture
NUSTO_D5_TEST_STATE_DRIFT_VALUE=dirty-final
expect_rejected "running tracked worktree drift before final recheck"
unset NUSTO_D5_TEST_STATE_DRIFT_VALUE
[[ -d "$(scenario_root 11111111-1111-4111-8111-111111111111)" && -d "$matrix" ]] \
  || fail "final state recheck removed diagnostics"

new_fixture
NUSTO_D5_TEST_STATE_DRIFT_VALUE=evidence-final
expect_rejected_with_evidence_drift "running evidence target drift before final recheck"
unset NUSTO_D5_TEST_STATE_DRIFT_VALUE
[[ -d "$(scenario_root 11111111-1111-4111-8111-111111111111)" && -d "$matrix" ]] \
  || fail "evidence drift failure removed diagnostics"

new_fixture
NUSTO_D5_TEST_STATE_DRIFT_VALUE=executable-final
expect_rejected "running executable drift before final recheck"
unset NUSTO_D5_TEST_STATE_DRIFT_VALUE

new_fixture
NUSTO_D5_TEST_MUTATE_BEFORE_CLEANUP=1
expect_rejected "cleanup without exact marker authority"
unset NUSTO_D5_TEST_MUTATE_BEFORE_CLEANUP
[[ -d "$(scenario_root 11111111-1111-4111-8111-111111111111)" ]] \
  || fail "ambiguous cleanup removed the run root"

new_fixture
NUSTO_D5_TEST_CORRUPT_TEMP_VALUE=1
expect_rejected "complete temporary evidence validation"
unset NUSTO_D5_TEST_CORRUPT_TEMP_VALUE
[[ -d "$(scenario_root 11111111-1111-4111-8111-111111111111)" && -d "$matrix" ]] \
  || fail "temporary evidence validation failure removed diagnostics"

new_fixture
NUSTO_D5_TEST_FAIL_PUBLISH_VALUE=1
expect_rejected "atomic publish failure"
unset NUSTO_D5_TEST_FAIL_PUBLISH_VALUE
[[ -d "$(scenario_root 11111111-1111-4111-8111-111111111111)" && -d "$matrix" ]] \
  || fail "publish failure removed marked diagnostics"

run_concurrent_published_replacement_fixture
run_concurrent_backup_swap_fixture
run_cleanup_rename_failure_fixture
run_cleanup_audit_failure_fixture

run_stable_runs_parent_swap_fixture

run_late_descendant_fixture
run_enumeration_failure_fixture

for child_mode in timeout error suppressed; do
  new_fixture
  cat >"$executable" <<'CHILD'
#!/bin/zsh
print -n -- $$ >"$NUSTO_D5_TEST_CHILD_PID_FILE"
/bin/zsh -c 'trap "" TERM; print -n -- $$ >"$1"; kill -STOP $$' child \
  "$NUSTO_D5_TEST_CHILD_PID_FILE.grandchild" &
for unused in {1..100}; do
  [[ -f "$NUSTO_D5_TEST_CHILD_PID_FILE.grandchild" ]] && break
  sleep 0.01
done
case "$NUSTO_D5_TEST_CHILD_MODE" in
  timeout)
    trap '' TERM
    kill -STOP $$
    ;;
  error)
    sleep 0.25
    exit 7
    ;;
  suppressed)
    sleep 0.25
    exit 70
    ;;
esac
CHILD
  chmod +x "$executable"
  NUSTO_D5_TEST_CHILD_MODE_VALUE="$child_mode"
  expect_rejected "real synthetic child $child_mode"
  unset NUSTO_D5_TEST_CHILD_MODE_VALUE
  launch_record="$matrix/synthetic-child.launch.json"
  for unused in {1..100}; do
    [[ -f "$launch_record" ]] && break
    sleep 0.02
  done
  [[ -f "$launch_record" ]] || {
    cat "$fixture_repo/last-driver.stderr.log" >&2
    fail "synthetic child launch identity timed out: $child_mode"
  }
  jq -e '(keys | sort) == ["launchedProcessIdentity"] and
      (.launchedProcessIdentity | keys | sort) == ["pid","startMicroseconds","startSeconds"]' \
    "$launch_record" >/dev/null || fail "invalid synthetic child launch identity: $child_mode"
  child_pid="$(jq -er '.launchedProcessIdentity.pid' "$launch_record")"
  [[ "$child_pid" == <1-> ]] || fail "missing synthetic child PID: $child_mode"
  ! ps -p "$child_pid" >/dev/null 2>&1 || fail "synthetic child was not reaped: $child_mode"
  grandchild_pid="$(<"$matrix/synthetic-child.pid.grandchild")"
  [[ "$grandchild_pid" == <1-> ]] || fail "missing synthetic grandchild PID: $child_mode"
  ! ps -p "$grandchild_pid" >/dev/null 2>&1 \
    || fail "synthetic grandchild survived cleanup: $child_mode"
  [[ -d "$(scenario_root 11111111-1111-4111-8111-111111111111)" ]] \
    || fail "failure cleanup removed marked roots: $child_mode"
  [[ -d "$matrix" ]] || fail "failure cleanup removed matrix diagnostics: $child_mode"
done

new_fixture
run_driver >/dev/null
jq -e '
  .buildCommit == $commit and .bundleIdentifier == "com.nusto.app.d5-evidence" and
  .dualInstanceTransactions == 1 and
  .interruptedDownloadTermination == "pass" and
  .interruptedStagingTermination == "pass" and
  .legacySweepMatrix == "pass" and .ambiguousOwnershipDeletes == 0 and
  .successfulInstallResidualBytes == 0 and .manualEvidence.status == "pass" and
  (.manualEvidence.scenarios["successfulInstall.install"].helperProcessIdentity | type) == "object" and
  .manualEvidence.scenarios["successfulInstall.install"].helperExitStatus == 0 and
  (.manualEvidence.scenarios["successfulInstall.install"].brokerProcessIdentity | type) == "object" and
  .manualEvidence.scenarios["successfulInstall.install"].brokerExitStatus == 0 and
  (.manualEvidence.scenarios["successfulInstall.install"].targetProcessIdentity | type) == "object" and
  .manualEvidence.scenarios["successfulInstall.install"].runtimeExitStatus == 0 and
  .manualEvidence.scenarios["successfulInstall.install"].runtimeTimedOut == false and
  (.manualEvidence.scenarios["interruptedDownload.terminator"].targetProcessIdentity | type) == "object" and
  .manualEvidence.scenarios["interruptedDownload.owner"].runtimeExitStatus == 137 and
  .manualEvidence.scenarios["interruptedDownload.owner"].runtimeTimedOut == false
' --arg commit "$fixture_commit" "$evidence" >/dev/null
[[ -z "$(find "$allowed_root/runs" -mindepth 1 -maxdepth 1 -print -quit)" ]] \
  || fail "successful synthetic matrix left a run root"
[[ ! -e "$matrix" ]] || fail "successful synthetic matrix left its driver root"

print "nusto_d5_update_evidence tests passed"
