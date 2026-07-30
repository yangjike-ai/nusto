#!/bin/zsh
set -euo pipefail
zmodload zsh/datetime

required_bundle_id='com.nusto.app.d5-evidence'
script_repo_root="$(cd "$(dirname "$0")/../.." && pwd -P)"
test_mode="${NUSTO_D5_TEST_MODE:-0}"

fail() {
  print -u2 -- "D5 evidence failed: $*"
  exit 1
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || fail "required command is unavailable: $1"
}

canonical_existing() {
  local supplied="$1"
  if [[ -d "$supplied" ]]; then
    (cd "$supplied" && pwd -P)
  else
    local parent="${supplied:h}" leaf="${supplied:t}"
    print -- "$(cd "$parent" && pwd -P)/$leaf"
  fi
}

path_below() {
  [[ "$1" == "$2"/* ]]
}

if [[ "$test_mode" == 1 ]]; then
  [[ -n "${NUSTO_D5_TEST_REPO_ROOT:-}" && -n "${NUSTO_D5_TEST_MATRIX_ROOT:-}" \
    && -n "${NUSTO_D5_TEST_APP:-}" && -n "${NUSTO_D5_TEST_BUILD_COMMIT:-}" ]] \
    || fail 'incomplete synthetic test seam'
  repo_root="$(cd "$NUSTO_D5_TEST_REPO_ROOT" && pwd -P)"
  [[ "$repo_root" != "$script_repo_root" ]] || fail 'synthetic seam cannot target the source repository'
else
  [[ "$test_mode" == 0 ]] || fail 'unknown test mode'
  [[ -z "${NUSTO_D5_TEST_REPO_ROOT:-}${NUSTO_D5_TEST_MATRIX_ROOT:-}${NUSTO_D5_TEST_APP:-}${NUSTO_D5_TEST_BUILD_COMMIT:-}${NUSTO_D5_TEST_MUTATE_MARKER_BEFORE_CLEANUP:-}${NUSTO_D5_TEST_SWAP_RUNS_BEFORE_CLEANUP:-}${NUSTO_D5_TEST_CHILD_MODE:-}${NUSTO_D5_TEST_CHILD_PID_FILE:-}${NUSTO_D5_TEST_CORRUPT_TEMP_EVIDENCE:-}${NUSTO_D5_TEST_FAIL_ATOMIC_PUBLISH:-}${NUSTO_D5_TEST_STATE_DRIFT:-}${NUSTO_D5_TEST_DESCENDANT_ENUMERATION_FAILURE:-}${NUSTO_D5_TEST_DESCENDANT_SNAPSHOT_GATE:-}${NUSTO_D5_TEST_REPLACE_EVIDENCE_AFTER_PUBLISH:-}${NUSTO_D5_TEST_SWAP_BACKUP_AFTER_PUBLISH:-}${NUSTO_D5_TEST_FAIL_CLEANUP_RENAME_AT:-}${NUSTO_D5_TEST_FAIL_CLEANUP_AUDIT_AT:-}" ]] \
    || fail 'synthetic inputs are forbidden in real mode'
  repo_root="$script_repo_root"
fi

cd "$repo_root"
require_command git
require_command jq
require_command shasum
require_command python3

evidence_supplied="${1:-docs/superpowers/evidence/2026-07-11-nusto-update-cleanup.json}"
if [[ "$evidence_supplied" == /* ]]; then
  evidence_path="$evidence_supplied"
else
  evidence_path="$repo_root/$evidence_supplied"
fi
[[ -f "$evidence_path" && ! -L "$evidence_path" ]] || fail 'evidence target must be an existing regular file'
evidence_path="$(canonical_existing "$evidence_path")"
path_below "$evidence_path" "$repo_root" || fail 'evidence target is outside the repository'
evidence_relative="${evidence_path#$repo_root/}"
if [[ "$test_mode" == 1 ]]; then
  [[ "$evidence_relative" == 'docs/superpowers/evidence/update.json' ]] \
    || fail 'synthetic seam requires its fixed fixture evidence target'
fi
git ls-files --error-unmatch -- "$evidence_relative" >/dev/null 2>&1 \
  || fail 'evidence target is not tracked'
[[ "$(stat -f '%u' "$evidence_path")" == "$(id -u)" ]] \
  || fail 'evidence target is not owned by the current user'
evidence_identity="$(stat -f '%d:%i' "$evidence_path")"
evidence_sha256="$(shasum -a 256 "$evidence_path" | awk '{print $1}')"
print -r -- "$evidence_sha256" | grep -Eq '^[0-9a-f]{64}$' || fail 'invalid evidence SHA-256'

git diff --quiet --ignore-submodules -- || fail 'tracked worktree is dirty'
git diff --cached --quiet --ignore-submodules -- || fail 'index is dirty'
head_commit="$(git rev-parse --verify HEAD)"
print -r -- "$head_commit" | grep -Eq '^[0-9a-f]{40}$' || fail 'HEAD is not a 40-character commit'

allowed_root="$repo_root/.build/d5-evidence"
derived_root="$allowed_root/DerivedData"
runs_root="$allowed_root/runs"
mkdir -p "$allowed_root" "$runs_root"
[[ ! -L "$allowed_root" && ! -L "$runs_root" ]] || fail 'evidence root must not be a symlink'
allowed_root="$(cd "$allowed_root" && pwd -P)"
derived_root="$allowed_root/DerivedData"
runs_root="$allowed_root/runs"

if [[ "$test_mode" == 1 ]]; then
  build_commit="$NUSTO_D5_TEST_BUILD_COMMIT"
  app="$NUSTO_D5_TEST_APP"
  matrix_root="$(cd "$NUSTO_D5_TEST_MATRIX_ROOT" && pwd -P)"
else
  require_command xcodebuild
  build_commit="$head_commit"
  xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug \
    -destination 'platform=macOS' -derivedDataPath "$derived_root" \
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) D5_EVIDENCE_HARNESS' \
    PRODUCT_BUNDLE_IDENTIFIER="$required_bundle_id" \
    NUSTO_D5_EVIDENCE_ALLOWED_ROOT="$allowed_root" build
  git diff --quiet --ignore-submodules -- || fail 'build changed a tracked file'
  git diff --cached --quiet --ignore-submodules -- || fail 'build changed the index'
  app="$derived_root/Build/Products/Debug/Nusto.app"
  matrix_root="$allowed_root/driver-$(date -u +%Y%m%dT%H%M%SZ)-$$"
  mkdir -m 700 "$matrix_root"
fi

[[ "$build_commit" == "$head_commit" ]] || fail 'build commit is stale'
git cat-file -e "$build_commit^{commit}" >/dev/null 2>&1 || fail 'build commit does not exist'
git merge-base --is-ancestor "$build_commit" HEAD || fail 'build commit is not an ancestor'

[[ -d "$matrix_root" && ! -L "$matrix_root" ]] || fail 'driver matrix root is invalid'
matrix_root="$(canonical_existing "$matrix_root")"
path_below "$matrix_root" "$allowed_root" || fail 'driver matrix root is outside the evidence root'
[[ "${matrix_root:t}" == driver-* && "$(stat -f '%u' "$matrix_root")" == "$(id -u)" ]] \
  || fail 'driver matrix authority is invalid'
driver_marker="$matrix_root/.nusto-d5-driver-root"
if [[ "$test_mode" == 0 ]]; then
  umask 077
  set -o noclobber
  print -n -- "$build_commit" >"$driver_marker"
  unsetopt noclobber
fi
[[ -f "$driver_marker" && ! -L "$driver_marker" \
  && "$(stat -f '%u' "$driver_marker")" == "$(id -u)" \
  && "$(stat -f '%z' "$driver_marker")" == 40 \
  && "$(<"$driver_marker")" == "$build_commit" ]] || fail 'driver marker authority is invalid'
driver_marker_identity="$(stat -f '%d:%i' "$driver_marker")"

[[ -d "$app" && ! -L "$app" ]] || fail 'conditioned app is missing or is a symlink'
app="$(canonical_existing "$app")"
[[ -d "$derived_root" && ! -L "$derived_root" ]] || fail 'conditioned DerivedData root is missing or ambiguous'
derived_canonical="$(cd "$derived_root" && pwd -P)"
path_below "$app" "$derived_canonical" || fail 'app is outside conditioned DerivedData'
executable="$app/Contents/MacOS/Nusto"
[[ -f "$executable" && -x "$executable" && ! -L "$executable" ]] || fail 'conditioned executable is invalid'
executable="$(canonical_existing "$executable")"
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null)" \
  || fail 'conditioned bundle identifier is unreadable'
[[ "$bundle_id" == "$required_bundle_id" ]] || fail 'wrong conditioned bundle identifier'
executable_sha256="$(shasum -a 256 "$executable" | awk '{print $1}')"
print -r -- "$executable_sha256" | grep -Eq '^[0-9a-f]{64}$' || fail 'invalid executable SHA-256'
executable_identity="$(stat -f '%d:%i' "$executable")"

require_final_state_binding() {
  local stage="$1" current_head
  current_head="$(git rev-parse --verify HEAD)"
  [[ "$current_head" == "$build_commit" ]] || fail "HEAD changed before $stage"
  git diff --quiet --ignore-submodules -- || fail "tracked worktree changed before $stage"
  git diff --cached --quiet --ignore-submodules -- || fail "index changed before $stage"
  [[ -f "$evidence_path" && ! -L "$evidence_path" \
    && "$(stat -f '%u' "$evidence_path")" == "$(id -u)" \
    && "$(stat -f '%d:%i' "$evidence_path")" == "$evidence_identity" \
    && "$(shasum -a 256 "$evidence_path" | awk '{print $1}')" == "$evidence_sha256" ]] \
    || fail "evidence target changed before $stage"
  [[ -f "$executable" && -x "$executable" && ! -L "$executable" \
    && "$(stat -f '%u' "$executable")" == "$(id -u)" \
    && "$(stat -f '%d:%i' "$executable")" == "$executable_identity" \
    && "$(shasum -a 256 "$executable" | awk '{print $1}')" == "$executable_sha256" ]] \
    || fail "conditioned executable changed before $stage"
}

inject_test_state_drift() {
  local stage="$1" requested="${NUSTO_D5_TEST_STATE_DRIFT:-}" kind
  [[ "$test_mode" == 1 && "$requested" == *-"$stage" ]] || return 0
  kind="${requested%-*}"
  case "$kind" in
    head)
      git commit --allow-empty -qm 'injected D5 HEAD drift'
      ;;
    dirty)
      print 'injected D5 tracked drift' >>"$repo_root/tracked.txt"
      ;;
    evidence)
      jq '. + {"external D5 evidence drift":true}' "$evidence_path" >"$evidence_path.injected"
      mv "$evidence_path.injected" "$evidence_path"
      ;;
    executable)
      print '# injected D5 executable drift' >>"$executable"
      ;;
    *) fail 'unknown synthetic state drift' ;;
  esac
}

marker_identity() {
  stat -f '%d:%i' "$1"
}

require_marker() {
  local run_id="$1" root="$2" expected_identity="${3:-}"
  local expected="$runs_root/$run_id" marker="$root/.nusto-d5-evidence-root"
  print -r -- "$run_id" | grep -Eq '^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$' \
    || fail "non-canonical run ID: $run_id"
  [[ "$root" == "$expected" ]] || fail "run root mismatch: $run_id"
  [[ -d "$root" && ! -L "$root" && "$(stat -f '%u' "$root")" == "$(id -u)" ]] \
    || fail "run root authority is invalid: $run_id"
  [[ "$(canonical_existing "$root")" == "$expected" ]] || fail "run root is not canonical: $run_id"
  [[ -f "$marker" && ! -L "$marker" && "$(stat -f '%u' "$marker")" == "$(id -u)" ]] \
    || fail "run marker authority is invalid: $run_id"
  [[ "$(stat -f '%z' "$marker")" == 36 && "$(<"$marker")" == "$run_id" ]] \
    || fail "run marker content mismatch: $run_id"
  if [[ -n "$expected_identity" ]]; then
    [[ "$(marker_identity "$marker")" == "$expected_identity" ]] \
      || fail "run marker identity changed: $run_id"
  fi
}

create_run_root() {
  local scenario="$1" run_id root
  run_id="$(uuidgen)"
  root="$runs_root/$run_id"
  mkdir -m 700 "$root"
  mkdir -m 700 "$root/Updates" "$root/Workspace" "$root/Settings" "$root/Output" "$root/Gates"
  umask 077
  set -o noclobber
  print -n -- "$run_id" >"$root/.nusto-d5-evidence-root"
  unsetopt noclobber
  require_marker "$run_id" "$root"
  jq -n --arg runID "$run_id" --arg scenario "$scenario" --arg runRoot "$root" \
    '{runID:$runID,scenario:$scenario,runRoot:$runRoot}' >"$matrix_root/$scenario.json"
  created_run_id="$run_id"
  created_run_root="$root"
}

wait_for_file() {
  local file_path="$1" timeout_seconds="$2" expected_body="${3:-}"
  local deadline=$(( EPOCHSECONDS + timeout_seconds ))
  while (( EPOCHSECONDS < deadline )); do
    if [[ -f "$file_path" && ! -L "$file_path" ]]; then
      if [[ -z "$expected_body" || "$(<"$file_path")" == "$expected_body" ]]; then
        return 0
      fi
      fail "unexpected file content: $file_path"
    fi
    sleep 0.05
  done
  return 1
}

process_identity_json() {
  python3 - "$1" <<'PY'
import ctypes
import json
import sys

class ProcBSDInfo(ctypes.Structure):
    _fields_ = [
        ("pbi_flags", ctypes.c_uint32), ("pbi_status", ctypes.c_uint32),
        ("pbi_xstatus", ctypes.c_uint32), ("pbi_pid", ctypes.c_uint32),
        ("pbi_ppid", ctypes.c_uint32), ("pbi_uid", ctypes.c_uint32),
        ("pbi_gid", ctypes.c_uint32), ("pbi_ruid", ctypes.c_uint32),
        ("pbi_rgid", ctypes.c_uint32), ("pbi_svuid", ctypes.c_uint32),
        ("pbi_svgid", ctypes.c_uint32), ("rfu_1", ctypes.c_uint32),
        ("pbi_comm", ctypes.c_char * 16), ("pbi_name", ctypes.c_char * 32),
        ("pbi_nfiles", ctypes.c_uint32), ("pbi_pgid", ctypes.c_uint32),
        ("pbi_pjobc", ctypes.c_uint32), ("e_tdev", ctypes.c_uint32),
        ("e_tpgid", ctypes.c_uint32), ("pbi_nice", ctypes.c_int32),
        ("pbi_start_tvsec", ctypes.c_uint64), ("pbi_start_tvusec", ctypes.c_uint64),
    ]

pid = int(sys.argv[1])
libproc = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
libproc.proc_pidinfo.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_uint64,
                                 ctypes.c_void_p, ctypes.c_int]
libproc.proc_pidinfo.restype = ctypes.c_int
info = ProcBSDInfo()
size = ctypes.sizeof(info)
read = libproc.proc_pidinfo(pid, 3, 0, ctypes.byref(info), size)
if read != size or info.pbi_pid != pid:
    raise SystemExit(3)
print(json.dumps({"pid": pid, "startSeconds": info.pbi_start_tvsec,
                  "startMicroseconds": info.pbi_start_tvusec}, separators=(",", ":")))
PY
}

descendant_processes_json() {
  local root_pid="$1" expected_identity="$2"
  if [[ "$test_mode" == 1 && "${NUSTO_D5_TEST_DESCENDANT_ENUMERATION_FAILURE:-0}" == 1 ]]; then
    return 74
  fi
  python3 - "$root_pid" "$expected_identity" <<'PY'
import ctypes
import json
import sys

class ProcBSDInfo(ctypes.Structure):
    _fields_ = [
        ("pbi_flags", ctypes.c_uint32), ("pbi_status", ctypes.c_uint32),
        ("pbi_xstatus", ctypes.c_uint32), ("pbi_pid", ctypes.c_uint32),
        ("pbi_ppid", ctypes.c_uint32), ("pbi_uid", ctypes.c_uint32),
        ("pbi_gid", ctypes.c_uint32), ("pbi_ruid", ctypes.c_uint32),
        ("pbi_rgid", ctypes.c_uint32), ("pbi_svuid", ctypes.c_uint32),
        ("pbi_svgid", ctypes.c_uint32), ("rfu_1", ctypes.c_uint32),
        ("pbi_comm", ctypes.c_char * 16), ("pbi_name", ctypes.c_char * 32),
        ("pbi_nfiles", ctypes.c_uint32), ("pbi_pgid", ctypes.c_uint32),
        ("pbi_pjobc", ctypes.c_uint32), ("e_tdev", ctypes.c_uint32),
        ("e_tpgid", ctypes.c_uint32), ("pbi_nice", ctypes.c_int32),
        ("pbi_start_tvsec", ctypes.c_uint64), ("pbi_start_tvusec", ctypes.c_uint64),
    ]

root_pid = int(sys.argv[1])
expected = json.loads(sys.argv[2])
libproc = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
libproc.proc_listallpids.argtypes = [ctypes.c_void_p, ctypes.c_int]
libproc.proc_listallpids.restype = ctypes.c_int
libproc.proc_listchildpids.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_int]
libproc.proc_listchildpids.restype = ctypes.c_int
libproc.proc_pidinfo.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_uint64,
                                 ctypes.c_void_p, ctypes.c_int]
libproc.proc_pidinfo.restype = ctypes.c_int
size = ctypes.sizeof(ProcBSDInfo)

def read_info(pid):
    info = ProcBSDInfo()
    read = libproc.proc_pidinfo(pid, 3, 0, ctypes.byref(info), size)
    if read != size or info.pbi_pid != pid:
        return None
    return info

def identity(info):
    return {"pid": int(info.pbi_pid), "startSeconds": int(info.pbi_start_tvsec),
            "startMicroseconds": int(info.pbi_start_tvusec)}

root_info = read_info(root_pid)
if root_info is None:
    print(json.dumps({"rootState": "absent", "descendants": []}, separators=(",", ":")))
    raise SystemExit(0)
if identity(root_info) != expected:
    raise SystemExit(75)

reported = libproc.proc_listallpids(None, 0)
if reported <= 0:
    raise SystemExit(76)
capacity = reported + max(64, reported // 4)
all_pids = (ctypes.c_int * capacity)()
listed = libproc.proc_listallpids(all_pids, ctypes.sizeof(all_pids))
if listed <= 0 or listed >= capacity:
    raise SystemExit(77)

child_buffer = (ctypes.c_int * capacity)()
queue = [(root_pid, 0)]
seen = {root_pid}
descendants = []
while queue:
    parent_pid, parent_depth = queue.pop(0)
    child_count = libproc.proc_listchildpids(parent_pid, child_buffer, ctypes.sizeof(child_buffer))
    if child_count < 0 or child_count >= capacity:
        raise SystemExit(78)
    for child_pid in child_buffer[:child_count]:
        if child_pid <= 0 or child_pid in seen:
            continue
        child_info = read_info(child_pid)
        if child_info is None or child_info.pbi_ppid != parent_pid:
            raise SystemExit(79)
        seen.add(child_pid)
        depth = parent_depth + 1
        descendants.append({"identity": identity(child_info), "depth": depth})
        queue.append((child_pid, depth))

final_root = read_info(root_pid)
if final_root is None:
    root_state = "exited"
elif identity(final_root) == expected:
    root_state = "present"
else:
    raise SystemExit(80)
descendants.sort(key=lambda item: (-item["depth"], item["identity"]["pid"]))
print(json.dumps({"rootState": root_state, "descendants": descendants}, separators=(",", ":")))
PY
}

typeset -a tracked_child_pids=()
typeset -A tracked_child_identities=()
typeset -A tracked_child_reaped=()
typeset -A tracked_child_descendants=()
typeset -A tracked_child_snapshot_gate=()
typeset -a cleanup_original_roots=()
typeset -a cleanup_staged_roots=()
typeset -A cleanup_run_marker_identities=()
cleanup_runs_staging=''
cleanup_matrix_staging=''
cleanup_runs_staging_identity=''
cleanup_matrix_staging_identity=''
cleanup_staged_matrix=''
cleanup_transaction_active=0
cleanup_transaction_committed=0
evidence_tmp=''
evidence_backup=''
evidence_backup_identity=''
evidence_backup_sha256=''
published_evidence_identity=''
published_evidence_sha256=''
role_summary=''
role_summary_rows=''
install_counts=''
marker_authority=''
cleanup_disarmed=0
evidence_published=0

file_matches_binding() {
  local file_path="$1" identity="$2" sha256="$3"
  [[ -f "$file_path" && ! -L "$file_path" && "$(stat -f '%u' "$file_path")" == "$(id -u)" \
    && "$(stat -f '%d:%i' "$file_path")" == "$identity" \
    && "$(shasum -a 256 "$file_path" | awk '{print $1}')" == "$sha256" ]]
}

remove_bound_evidence_backup() {
  [[ -n "$evidence_backup" ]] || return 0
  if ! file_matches_binding "$evidence_backup" "$evidence_backup_identity" "$evidence_backup_sha256"; then
    print -u2 -- 'D5 evidence backup CAS mismatch; preserving concurrent backup object'
    return 1
  fi
  rm "$evidence_backup" || return 1
  evidence_backup=''
  evidence_backup_identity=''
  evidence_backup_sha256=''
}

rollback_published_evidence() {
  if ! file_matches_binding "$evidence_path" "$published_evidence_identity" "$published_evidence_sha256"; then
    print -u2 -- 'D5 evidence published evidence CAS mismatch; preserving concurrent evidence object'
    return 1
  fi
  if ! file_matches_binding "$evidence_backup" "$evidence_backup_identity" "$evidence_backup_sha256"; then
    print -u2 -- 'D5 evidence backup CAS mismatch; preserving published and concurrent backup objects'
    return 1
  fi
  # Recheck both compare-and-swap operands immediately before the restoring rename.
  file_matches_binding "$evidence_path" "$published_evidence_identity" "$published_evidence_sha256" \
    || return 1
  file_matches_binding "$evidence_backup" "$evidence_backup_identity" "$evidence_backup_sha256" \
    || return 1
  mv -f "$evidence_backup" "$evidence_path" || return 1
  evidence_backup=''
  evidence_backup_identity=''
  evidence_backup_sha256=''
  evidence_published=0
  [[ -f "$evidence_path" && ! -L "$evidence_path" \
    && "$(shasum -a 256 "$evidence_path" | awk '{print $1}')" == "$evidence_sha256" ]]
}

staged_run_has_authority() {
  local run_id="$1" staged="$2" identity="$3"
  local marker="$staged/.nusto-d5-evidence-root"
  [[ -d "$staged" && ! -L "$staged" && "$(stat -f '%u' "$staged")" == "$(id -u)" \
    && -f "$marker" && ! -L "$marker" && "$(stat -f '%d:%i' "$marker")" == "$identity" \
    && "$(stat -f '%u' "$marker")" == "$(id -u)" && "$(stat -f '%z' "$marker")" == 36 \
    && "$(<"$marker")" == "$run_id" ]]
}

staged_matrix_has_authority() {
  local staged="$1"
  local marker="$staged/.nusto-d5-driver-root"
  if [[ -d "$staged" && ! -L "$staged" && "$(stat -f '%u' "$staged")" == "$(id -u)" \
    && -f "$marker" && ! -L "$marker" \
    && "$(stat -f '%d:%i' "$marker")" == "$driver_marker_identity" \
    && "$(stat -f '%u' "$marker")" == "$(id -u)" \
    && "$(stat -f '%z' "$marker")" == 40 && "$(<"$marker")" == "$build_commit" ]]; then
    return 0
  fi
  print -u2 -- "D5 evidence matrix authority mismatch: path=$staged markerIdentity=$(stat -f '%d:%i' "$marker" 2>/dev/null || print absent) expected=$driver_marker_identity"
  return 1
}

rollback_staged_diagnostics() {
  local failed=0 index original staged run_id identity
  [[ "$cleanup_transaction_active" == 1 && "$cleanup_transaction_committed" == 0 ]] || return 0
  if [[ -n "$cleanup_staged_matrix" && -e "$cleanup_staged_matrix" ]]; then
    if [[ -e "$matrix_root" ]] || ! staged_matrix_has_authority "$cleanup_staged_matrix"; then
      print -u2 -- "D5 evidence could not restore staged matrix; preserved at $cleanup_staged_matrix"
      failed=1
    elif ! mv "$cleanup_staged_matrix" "$matrix_root"; then
      print -u2 -- "D5 evidence matrix rollback failed; preserved at $cleanup_staged_matrix"
      failed=1
    else
      cleanup_staged_matrix=''
    fi
  fi
  for (( index=${#cleanup_staged_roots[@]}; index >= 1; index-- )); do
    original="${cleanup_original_roots[$index]}"
    staged="${cleanup_staged_roots[$index]}"
    run_id="${original:t}"
    identity="${cleanup_run_marker_identities[$run_id]:-}"
    if [[ -e "$original" || -z "$identity" || ! -e "$staged" ]] \
      || ! staged_run_has_authority "$run_id" "$staged" "$identity"; then
      print -u2 -- "D5 evidence could not restore staged run root; preserved at $staged"
      failed=1
      continue
    fi
    if ! mv "$staged" "$original"; then
      print -u2 -- "D5 evidence run-root rollback failed; preserved at $staged"
      failed=1
    fi
  done
  if [[ -n "$cleanup_runs_staging" && -d "$cleanup_runs_staging" ]]; then
    if [[ "$(stat -f '%d:%i' "$cleanup_runs_staging")" == "$cleanup_runs_staging_identity" ]]; then
      rmdir "$cleanup_runs_staging" 2>/dev/null || failed=1
    else
      print -u2 -- "D5 evidence run cleanup staging CAS mismatch; preserving $cleanup_runs_staging"
      failed=1
    fi
  fi
  if [[ -n "$cleanup_matrix_staging" && -d "$cleanup_matrix_staging" ]]; then
    if [[ "$(stat -f '%d:%i' "$cleanup_matrix_staging")" == "$cleanup_matrix_staging_identity" ]]; then
      rmdir "$cleanup_matrix_staging" 2>/dev/null || failed=1
    else
      print -u2 -- "D5 evidence matrix cleanup staging CAS mismatch; preserving $cleanup_matrix_staging"
      failed=1
    fi
  fi
  cleanup_transaction_active=0
  return "$failed"
}

track_direct_child() {
  tracked_child_pids+=("$1")
  tracked_child_identities[$1]="$2"
  tracked_child_reaped[$1]=0
  tracked_child_descendants[$1]='[]'
  tracked_child_snapshot_gate[$1]=0
}

snapshot_direct_child_descendants() {
  local pid="$1" enumeration discovered merged
  if ! enumeration="$(descendant_processes_json "$pid" "${tracked_child_identities[$pid]:-}" 2>/dev/null)"; then
    print -u2 -- "D5 evidence descendant enumeration failed closed for direct child $pid"
    return 1
  fi
  jq -e '
    (keys | sort) == ["descendants","rootState"] and
    (.rootState == "present" or .rootState == "exited" or .rootState == "absent") and
    (.descendants | type == "array")
  ' <<<"$enumeration" >/dev/null || {
    print -u2 -- "D5 evidence descendant enumeration returned invalid data for direct child $pid"
    return 1
  }
  discovered="$(jq -c '.descendants' <<<"$enumeration")"
  merged="$(jq -cn --argjson previous "${tracked_child_descendants[$pid]:-[]}" \
    --argjson discovered "$discovered" '
      ($previous + $discovered) |
      unique_by(.identity | [.pid,.startSeconds,.startMicroseconds]) |
      sort_by([-.depth,.identity.pid])
    ')" || return 1
  tracked_child_descendants[$pid]="$merged"
}

bind_direct_child_identity() {
  local pid="$1" identity attempt state
  for attempt in {1..20}; do
    identity="$(process_identity_json "$pid" 2>/dev/null || true)"
    if [[ -n "$identity" ]]; then
      tracked_child_identities[$pid]="$identity"
      bound_identity="$identity"
      return 0
    fi
    state="$(process_state "$pid")"
    [[ -n "$state" && "$state" != Z* ]] || break
    sleep 0.01
  done
  state="$(process_state "$pid")"
  if [[ -z "$state" || "$state" == Z* ]]; then
    set +e
    wait "$pid" 2>/dev/null
    set -e
    mark_direct_child_reaped "$pid"
  fi
  return 1
}

mark_direct_child_reaped() {
  tracked_child_reaped[$1]=1
}

launch_role() {
  local scenario="$1" role="$2" run_id="$3" root="$4"
  local output="$root/Output/$role.json" start_gate="${5:-}" continue_gate="${6:-}"
  local stdout="$root/Output/$role.stdout.log" stderr="$root/Output/$role.stderr.log"
  local -a environment=(
    "NUSTO_D5_EVIDENCE_MODE=1"
    "NUSTO_D5_EVIDENCE_RUN_ID=$run_id"
    "NUSTO_D5_EVIDENCE_ROOT=$root"
    "NUSTO_D5_EVIDENCE_SCENARIO=$scenario"
    "NUSTO_D5_EVIDENCE_ROLE=$role"
    "NUSTO_D5_EVIDENCE_OUTPUT=$output"
  )
  [[ -z "$start_gate" ]] || environment+=("NUSTO_D5_EVIDENCE_START_GATE=$start_gate")
  [[ -z "$continue_gate" ]] || environment+=("NUSTO_D5_EVIDENCE_CONTINUE_GATE=$continue_gate")
  require_marker "$run_id" "$root"
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$root" TMPDIR="$root" \
    "${environment[@]}" "$executable" >"$stdout" 2>"$stderr" &
  launched_pid=$!
  launched_output="$output"
  track_direct_child "$launched_pid" ''
  bind_direct_child_identity "$launched_pid" \
    || fail "could not capture exact launch identity: $scenario/$role"
  launched_identity="$bound_identity"
  jq -n --argjson identity "$launched_identity" '{launchedProcessIdentity:$identity}' \
    >"${output%.json}.launch.json"
}

process_state() {
  ps -p "$1" -o state= 2>/dev/null | tr -d '[:space:]'
}

stop_exact_identity() {
  local identity="$1" label="$2" pid live_identity state deadline
  pid="$(jq -er '.pid' <<<"$identity")"
  live_identity="$(process_identity_json "$pid" 2>/dev/null || true)"
  [[ "$live_identity" == "$identity" ]] || return 0
  kill -STOP "$pid" 2>/dev/null || true
  deadline=$(( EPOCHSECONDS + 2 ))
  while (( EPOCHSECONDS < deadline )); do
    live_identity="$(process_identity_json "$pid" 2>/dev/null || true)"
    [[ "$live_identity" == "$identity" ]] || return 0
    state="$(process_state "$pid")"
    [[ "$state" == T* ]] && return 0
    sleep 0.02
  done
  print -u2 -- "D5 evidence could not freeze exact $label $pid"
  return 1
}

publish_snapshot_race_gate() {
  local pid="$1" gate="${NUSTO_D5_TEST_DESCENDANT_SNAPSHOT_GATE:-}" ready
  [[ "$test_mode" == 1 && -n "$gate" && "${tracked_child_snapshot_gate[$pid]:-0}" == 0 ]] \
    || return 0
  [[ "$gate" == "$matrix_root/synthetic-child.pid.first-snapshot" \
    && "${NUSTO_D5_TEST_CHILD_PID_FILE:-}" == "$matrix_root/synthetic-child.pid" ]] \
    || return 1
  umask 077
  set -o noclobber
  print -n first-snapshot >"$gate" || {
    unsetopt noclobber
    return 1
  }
  unsetopt noclobber
  tracked_child_snapshot_gate[$pid]=1
  ready="$NUSTO_D5_TEST_CHILD_PID_FILE.race-ready"
  wait_for_file "$ready" 3 ready || {
    print -u2 -- 'D5 evidence late-descendant race did not become ready'
    return 1
  }
}

confirm_tracked_descendants_absent() {
  local pid="$1" failed=0 descendant identity descendant_pid live_identity deadline
  while IFS= read -r descendant; do
    [[ -n "$descendant" ]] || continue
    identity="$(jq -c '.identity' <<<"$descendant")"
    descendant_pid="$(jq -er '.identity.pid' <<<"$descendant")"
    deadline=$(( EPOCHSECONDS + 2 ))
    while (( EPOCHSECONDS < deadline )); do
      live_identity="$(process_identity_json "$descendant_pid" 2>/dev/null || true)"
      [[ "$live_identity" == "$identity" ]] || break
      sleep 0.02
    done
    live_identity="$(process_identity_json "$descendant_pid" 2>/dev/null || true)"
    if [[ "$live_identity" == "$identity" ]]; then
      print -u2 -- "D5 evidence cleanup could not remove exact descendant $descendant_pid"
      failed=1
    fi
  done < <(jq -c '.[]' <<<"${tracked_child_descendants[$pid]:-[]}")
  return "$failed"
}

cleanup_direct_children() {
  local cleanup_failed=0 pid state live_identity deadline descendant identity descendant_pid
  local snapshot_ok before_count after_count fixed iteration
  for pid in "${tracked_child_pids[@]}"; do
    snapshot_ok=1
    snapshot_direct_child_descendants "$pid" || {
      snapshot_ok=0
      cleanup_failed=1
    }
    if [[ "$snapshot_ok" == 1 ]]; then
      publish_snapshot_race_gate "$pid" || cleanup_failed=1
    fi
    if [[ "${tracked_child_reaped[$pid]:-0}" == 0 ]]; then
      identity="${tracked_child_identities[$pid]:-}"
      [[ -z "$identity" ]] || stop_exact_identity "$identity" 'direct child' || cleanup_failed=1
    fi

    fixed=0
    if [[ "$snapshot_ok" == 1 ]]; then
      for iteration in {1..20}; do
        snapshot_direct_child_descendants "$pid" || {
          cleanup_failed=1
          snapshot_ok=0
          break
        }
        before_count="$(jq 'length' <<<"${tracked_child_descendants[$pid]:-[]}")"
        while IFS= read -r descendant; do
          [[ -n "$descendant" ]] || continue
          identity="$(jq -c '.identity' <<<"$descendant")"
          stop_exact_identity "$identity" 'descendant' || cleanup_failed=1
        done < <(jq -c '.[]' <<<"${tracked_child_descendants[$pid]:-[]}")
        snapshot_direct_child_descendants "$pid" || {
          cleanup_failed=1
          snapshot_ok=0
          break
        }
        after_count="$(jq 'length' <<<"${tracked_child_descendants[$pid]:-[]}")"
        if [[ "$after_count" == "$before_count" ]]; then
          fixed=1
          break
        fi
      done
      if [[ "$snapshot_ok" == 1 && "$fixed" == 0 ]]; then
        print -u2 -- "D5 evidence process tree did not reach a fixed point for direct child $pid"
        cleanup_failed=1
      fi
    fi

    while IFS= read -r descendant; do
      [[ -n "$descendant" ]] || continue
      identity="$(jq -c '.identity' <<<"$descendant")"
      descendant_pid="$(jq -er '.identity.pid' <<<"$descendant")"
      live_identity="$(process_identity_json "$descendant_pid" 2>/dev/null || true)"
      [[ "$live_identity" == "$identity" ]] || continue
      kill -TERM "$descendant_pid" 2>/dev/null || true
      deadline=$(( EPOCHSECONDS + 2 ))
      while (( EPOCHSECONDS < deadline )); do
        live_identity="$(process_identity_json "$descendant_pid" 2>/dev/null || true)"
        [[ "$live_identity" == "$identity" ]] || break
        sleep 0.02
      done
      live_identity="$(process_identity_json "$descendant_pid" 2>/dev/null || true)"
      if [[ "$live_identity" == "$identity" ]]; then
        kill -KILL "$descendant_pid" 2>/dev/null || true
        deadline=$(( EPOCHSECONDS + 2 ))
        while (( EPOCHSECONDS < deadline )); do
          live_identity="$(process_identity_json "$descendant_pid" 2>/dev/null || true)"
          [[ "$live_identity" == "$identity" ]] || break
          sleep 0.02
        done
      fi
    done < <(jq -c '.[]' <<<"${tracked_child_descendants[$pid]:-[]}")

    if [[ "${tracked_child_reaped[$pid]:-0}" != 0 ]]; then
      confirm_tracked_descendants_absent "$pid" || cleanup_failed=1
      continue
    fi
    state="$(process_state "$pid")"
    if [[ -n "$state" && "$state" != Z* ]]; then
      live_identity="$(process_identity_json "$pid" 2>/dev/null || true)"
      if [[ -z "${tracked_child_identities[$pid]}" && -n "$live_identity" ]]; then
        tracked_child_identities[$pid]="$live_identity"
      fi
      if [[ -z "$live_identity" || "$live_identity" != "${tracked_child_identities[$pid]}" ]]; then
        print -u2 -- "D5 evidence cleanup refused identity mismatch for direct child $pid"
        cleanup_failed=1
        continue
      fi
      kill -TERM "$pid" 2>/dev/null || true
      deadline=$(( EPOCHSECONDS + 2 ))
      while (( EPOCHSECONDS < deadline )); do
        state="$(process_state "$pid")"
        [[ -z "$state" || "$state" == Z* ]] && break
        sleep 0.02
      done
      state="$(process_state "$pid")"
      if [[ -n "$state" && "$state" != Z* ]]; then
        live_identity="$(process_identity_json "$pid" 2>/dev/null || true)"
        if [[ "$live_identity" != "${tracked_child_identities[$pid]}" ]]; then
          print -u2 -- "D5 evidence cleanup refused reused PID $pid"
          cleanup_failed=1
          continue
        fi
        kill -KILL "$pid" 2>/dev/null || true
      fi
    fi
    set +e
    wait "$pid" 2>/dev/null
    set -e
    mark_direct_child_reaped "$pid"
    [[ -z "$(process_state "$pid")" ]] || cleanup_failed=1
    confirm_tracked_descendants_absent "$pid" || cleanup_failed=1
  done
  return "$cleanup_failed"
}

driver_exit_trap() {
  local original_status="$1" final_status="$1"
  trap - EXIT INT TERM
  if [[ "$cleanup_disarmed" == 0 ]]; then
    set +e
    rollback_staged_diagnostics
    [[ $? == 0 ]] || final_status=1
    cleanup_direct_children
    [[ $? == 0 ]] || final_status=1
    if [[ "$evidence_published" == 1 ]]; then
      rollback_published_evidence || final_status=1
    fi
    [[ -z "$evidence_tmp" ]] || rm -f "$evidence_tmp"
    remove_bound_evidence_backup || final_status=1
    [[ -z "$role_summary" ]] || rm -f "$role_summary"
    [[ -z "$role_summary_rows" ]] || rm -f "$role_summary_rows"
    [[ -z "$install_counts" ]] || rm -f "$install_counts"
    [[ -z "$marker_authority" ]] || rm -f "$marker_authority"
    set -e
  fi
  [[ "$original_status" == 0 && "$final_status" != 0 ]] \
    && print -u2 -- 'D5 evidence cleanup failed'
  exit "$final_status"
}

trap 'driver_exit_trap $?' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

wait_process_bounded() {
  local pid="$1" output="$2" timeout_seconds="$3" allow_nonzero="${4:-0}"
  local deadline=$(( EPOCHSECONDS + timeout_seconds )) state exit_code
  local identity="${tracked_child_identities[$pid]}"
  while (( EPOCHSECONDS < deadline )); do
    snapshot_direct_child_descendants "$pid" || return 1
    state="$(process_state "$pid")"
    [[ -z "$state" || "$state" == Z* ]] && break
    sleep 0.05
  done
  snapshot_direct_child_descendants "$pid" || return 1
  state="$(process_state "$pid")"
  if [[ -n "$state" && "$state" != Z* ]]; then
    jq -n --argjson identity "$identity" \
      '{launchedProcessIdentity:$identity,exitStatus:null,timedOut:true}' \
      >"${output%.json}.runtime.json"
    return 1
  fi
  set +e
  wait "$pid"
  exit_code=$?
  set -e
  mark_direct_child_reaped "$pid"
  jq -n --argjson identity "$identity" --argjson exitCode "$exit_code" \
    '{launchedProcessIdentity:$identity,exitStatus:$exitCode,timedOut:false}' \
    >"${output%.json}.runtime.json"
  [[ "$allow_nonzero" == 1 || "$exit_code" == 0 ]]
}

publish_gate() {
  local file_path="$1" run_id="$2"
  local temporary="${file_path:h}/.driver-gate-$$-$RANDOM.tmp"
  umask 077
  print -n -- "$run_id" >"$temporary"
  mv "$temporary" "$file_path"
}

run_dual_instance() {
  create_run_root dualInstance
  local run_id="$created_run_id" root="$created_run_root"
  local start="$root/Gates/owner-start" continue="$root/Gates/owner-continue"
  launch_role dualInstance owner "$run_id" "$root" "$start" "$continue"
  local owner_pid="$launched_pid" owner_output="$launched_output"
  wait_for_file "$start" 60 "$run_id" || fail 'dual owner start gate timed out'
  wait_for_file "$owner_output" 5 || fail 'dual owner result timed out'
  launch_role dualInstance contender "$run_id" "$root"
  local contender_pid="$launched_pid" contender_output="$launched_output"
  wait_process_bounded "$contender_pid" "$contender_output" 60 \
    || fail 'dual contender failed or timed out'
  wait_for_file "$contender_output" 5 || fail 'dual contender result is missing'
  publish_gate "$continue" "$run_id"
  wait_process_bounded "$owner_pid" "$owner_output" 60 || fail 'dual owner failed or timed out'
}

run_interrupted() {
  local scenario="$1"
  create_run_root "$scenario"
  local run_id="$created_run_id" root="$created_run_root" start="$created_run_root/Gates/owner-start"
  launch_role "$scenario" owner "$run_id" "$root" "$start"
  local owner_pid="$launched_pid" owner_output="$launched_output"
  wait_for_file "$start" 60 "$run_id" || fail "$scenario owner start gate timed out"
  wait_for_file "$owner_output" 5 || fail "$scenario owner result timed out"
  launch_role "$scenario" terminator "$run_id" "$root"
  local terminator_pid="$launched_pid" terminator_output="$launched_output"

  # The owner must be reaped while the terminator is polling exact absence.  Poll only
  # until the launched child becomes a zombie, then immediately wait in this parent.
  local deadline=$(( EPOCHSECONDS + 15 )) state
  while (( EPOCHSECONDS < deadline )); do
    state="$(process_state "$owner_pid")"
    [[ -z "$state" || "$state" == Z* ]] && break
    sleep 0.02
  done
  state="$(process_state "$owner_pid")"
  [[ -z "$state" || "$state" == Z* ]] || fail "$scenario owner termination timed out"
  set +e
  wait "$owner_pid"
  local owner_status=$?
  set -e
  mark_direct_child_reaped "$owner_pid"
  jq -n --argjson identity "${tracked_child_identities[$owner_pid]}" --argjson exitCode "$owner_status" \
    '{launchedProcessIdentity:$identity,exitStatus:$exitCode,timedOut:false}' \
    >"${owner_output%.json}.runtime.json"
  [[ "$owner_status" != 0 ]] || fail "$scenario owner was not terminated"

  wait_process_bounded "$terminator_pid" "$terminator_output" 15 \
    || fail "$scenario terminator failed or timed out"
  wait_for_file "$terminator_output" 5 || fail "$scenario terminator result is missing"
  launch_role "$scenario" recovery "$run_id" "$root"
  local recovery_pid="$launched_pid" recovery_output="$launched_output"
  wait_process_bounded "$recovery_pid" "$recovery_output" 60 \
    || fail "$scenario recovery failed or timed out"
  wait_for_file "$recovery_output" 5 || fail "$scenario recovery result is missing"
}

run_legacy_sweep() {
  create_run_root legacySweep
  local run_id="$created_run_id" root="$created_run_root"
  local downloads="$root/Updates/Downloads" staging="$root/Updates/Staging"
  mkdir "$downloads" "$staging"
  mkdir "$downloads/A9913505-DCD1-47CE-A70A-D6A92D96E913"
  print accepted >"$downloads/A9913505-DCD1-47CE-A70A-D6A92D96E913/payload.bin"
  mkdir -p "$staging/2.3.4/Nusto.app/Contents"
  print accepted >"$staging/2.3.4/Nusto.app/Contents/payload.bin"
  print '#!/bin/zsh' >"$staging/install-2.3.4.zsh"
  touch -t 202001010000 \
    "$downloads/A9913505-DCD1-47CE-A70A-D6A92D96E913" \
    "$staging/2.3.4" "$staging/install-2.3.4.zsh"

  # Ambiguous controls span age, grammar, kind/identity, symlink, and nesting.
  mkdir "$downloads/B9913505-DCD1-47CE-A70A-D6A92D96E913"
  print young >"$downloads/B9913505-DCD1-47CE-A70A-D6A92D96E913/payload.bin"
  mkdir "$downloads/d9913505-dcd1-47ce-a70a-d6a92d96e913"
  print malformed >"$downloads/d9913505-dcd1-47ce-a70a-d6a92d96e913/payload.bin"
  print wrong-kind >"$downloads/E9913505-DCD1-47CE-A70A-D6A92D96E913"
  ln -s "$downloads/d9913505-dcd1-47ce-a70a-d6a92d96e913" \
    "$downloads/F9913505-DCD1-47CE-A70A-D6A92D96E913"
  mkdir -p "$downloads/nested/D9913505-DCD1-47CE-A70A-D6A92D96E913"
  print nested >"$downloads/nested/D9913505-DCD1-47CE-A70A-D6A92D96E913/payload.bin"
  mkdir "$staging/release-latest" "$staging/install-9.10.11.zsh"
  print wrong-kind >"$staging/8.9.0"
  print unsafe >"$staging/install-release.zsh"
  touch -t 202001010000 \
    "$downloads/d9913505-dcd1-47ce-a70a-d6a92d96e913" \
    "$downloads/E9913505-DCD1-47CE-A70A-D6A92D96E913" "$downloads/nested" \
    "$staging/release-latest" "$staging/install-9.10.11.zsh" \
    "$staging/8.9.0" "$staging/install-release.zsh"
  launch_role legacySweep sweep "$run_id" "$root"
  local pid="$launched_pid" output="$launched_output"
  wait_process_bounded "$pid" "$output" 60 || fail 'legacy sweep failed or timed out'
  wait_for_file "$output" 5 || fail 'legacy sweep result is missing'
}

run_successful_install() {
  create_run_root successfulInstall
  local run_id="$created_run_id" root="$created_run_root"
  launch_role successfulInstall install "$run_id" "$root"
  local pid="$launched_pid" output="$launched_output"
  wait_process_bounded "$pid" "$output" 120 || fail 'successful install failed or timed out'
  wait_for_file "$output" 5 || fail 'successful install result is missing'
  jq -e '.status == "success" and .disposition == "installed" and
      .helperProcessIdentity != null and .helperExitStatus == 0 and
      .brokerProcessIdentity != null and .brokerExitStatus == 0' \
    "$output" >/dev/null || fail 'install result does not prove exact helper and broker completion'
}

run_synthetic_child_failure_probe() {
  local mode="$1" output="$matrix_root/synthetic-child.json"
  local stdout="$matrix_root/synthetic-child.stdout.log" stderr="$matrix_root/synthetic-child.stderr.log"
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    NUSTO_D5_TEST_CHILD_PID_FILE="$NUSTO_D5_TEST_CHILD_PID_FILE" \
    NUSTO_D5_TEST_CHILD_MODE="$mode" \
    "$executable" >"$stdout" 2>"$stderr" &
  launched_pid=$!
  track_direct_child "$launched_pid" ''
  bind_direct_child_identity "$launched_pid" \
    || fail 'could not capture synthetic child launch identity'
  launched_identity="$bound_identity"
  jq -n --argjson identity "$launched_identity" '{launchedProcessIdentity:$identity}' \
    >"${output%.json}.launch.json"
  if wait_process_bounded "$launched_pid" "$output" 1; then
    fail "synthetic $mode child unexpectedly succeeded"
  fi
  fail "synthetic $mode child failed as injected"
}

if [[ "$test_mode" == 0 ]]; then
  run_dual_instance
  run_interrupted interruptedDownload
  run_interrupted interruptedStaging
  run_legacy_sweep
  run_successful_install
elif [[ -n "${NUSTO_D5_TEST_CHILD_MODE:-}" ]]; then
  [[ "$NUSTO_D5_TEST_CHILD_MODE" == timeout || "$NUSTO_D5_TEST_CHILD_MODE" == error \
    || "$NUSTO_D5_TEST_CHILD_MODE" == suppressed ]] \
    || fail 'unknown synthetic child mode'
  [[ "$NUSTO_D5_TEST_CHILD_PID_FILE" == "$matrix_root/synthetic-child.pid" ]] \
    || fail 'synthetic child PID file escaped the fixture matrix'
  run_synthetic_child_failure_probe "$NUSTO_D5_TEST_CHILD_MODE"
fi

regular_owned_file() {
  [[ -f "$1" && ! -L "$1" && "$(stat -f '%u' "$1")" == "$(id -u)" ]]
}

expected_manifests=$'dualInstance.json\ninterruptedDownload.json\ninterruptedStaging.json\nlegacySweep.json\nsuccessfulInstall.json'
actual_manifests="$(find "$matrix_root" -mindepth 1 -maxdepth 1 -type f -name '*.json' -print \
  | sed 's#^.*/##' | sort)"
[[ "$actual_manifests" == "$expected_manifests" ]] || fail 'scenario manifest set is incomplete or unexpected'

role_result_path() {
  local scenario="$1" role="$2"
  local manifest="$matrix_root/$scenario.json"
  [[ -f "$manifest" ]] || fail "missing scenario manifest: $scenario"
  local run_id root
  jq -e --arg scenario "$scenario" '
    (keys | sort) == ["runID","runRoot","scenario"] and .scenario == $scenario
  ' "$manifest" >/dev/null || fail "invalid scenario manifest: $scenario"
  run_id="$(jq -er '.runID' "$manifest")"
  root="$(jq -er '.runRoot' "$manifest")"
  [[ "$root" == "$runs_root/$run_id" ]] || fail "scenario manifest root mismatch: $scenario"
  print -- "$root/Output/$role.json"
}

validate_role() {
  local scenario="$1" role="$2" expected_disposition="$3" expected_phase="$4"
  local result="$(role_result_path "$scenario" "$role")"
  local runtime="${result%.json}.runtime.json" launch="${result%.json}.launch.json"
  local stdout="${result%.json}.stdout.log" stderr="${result%.json}.stderr.log"
  regular_owned_file "$result" || fail "missing or ambiguous role result: $scenario/$role"
  regular_owned_file "$runtime" || fail "missing role runtime: $scenario/$role"
  regular_owned_file "$launch" || fail "missing launch identity: $scenario/$role"
  regular_owned_file "$stdout" || fail "missing role stdout: $scenario/$role"
  regular_owned_file "$stderr" || fail "missing role stderr: $scenario/$role"
  [[ "$(stat -f '%z' "$result")" -le 1048576 ]] || fail "oversized role result: $scenario/$role"
  local manifest="$matrix_root/$scenario.json" run_id root expected_output
  local expected_start=null expected_continue=null
  run_id="$(jq -er '.runID' "$manifest")"
  root="$(jq -er '.runRoot' "$manifest")"
  expected_output="$root/Output/$role.json"
  if [[ "$role" == owner ]]; then
    expected_start="\"$root/Gates/owner-start\""
  fi
  if [[ "$scenario" == dualInstance && "$role" == owner ]]; then
    expected_continue="\"$root/Gates/owner-continue\""
  fi
  require_marker "$run_id" "$root"
  jq -e \
    --arg runID "$run_id" --arg scenario "$scenario" --arg role "$role" \
    --arg root "$root" --arg output "$expected_output" --arg executable "$executable" \
    --arg bundle "$required_bundle_id" --arg disposition "$expected_disposition" --arg phase "$expected_phase" \
    --argjson expectedStart "$expected_start" --argjson expectedContinue "$expected_continue" '
      def nonnegativeInteger: type == "number" and . >= 0 and floor == .;
      def positiveInteger: nonnegativeInteger and . > 0;
      def processIdentity:
        (keys | sort) == ["pid","startMicroseconds","startSeconds"] and
        (.pid | positiveInteger) and (.startSeconds | positiveInteger) and
        (.startMicroseconds | nonnegativeInteger and . < 1000000);
      (keys | sort) == (["acceptedNames","ambiguousDeletionCount","app","brokerExitStatus","brokerProcessIdentity","configuration","disposition","error","finalizedObjects","helperExitStatus","helperProcessIdentity","isolation","legacyMarkerIdentity","observedPhase","preservedNames","residuals","role","runID","scenario","schemaVersion","sentinelSHA256","status","targetProcessIdentity","transactionCount","transactionID"] | sort) and
      (.configuration | keys | sort) == (["continueGate","output","runRoot","settingsRoot","startGate","updatesRoot","workspaceRoot"] | sort) and
      (.app | keys | sort) == ["bundleIdentifier","executablePath","processIdentity"] and
      (.app.processIdentity | processIdentity) and
      (.targetProcessIdentity == null or (.targetProcessIdentity | processIdentity)) and
      (.helperProcessIdentity == null or (.helperProcessIdentity | processIdentity)) and
      (.brokerProcessIdentity == null or (.brokerProcessIdentity | processIdentity)) and
      (.helperExitStatus == null or (.helperExitStatus | nonnegativeInteger and . <= 255)) and
      (.brokerExitStatus == null or (.brokerExitStatus | nonnegativeInteger and . <= 255)) and
      (.transactionCount == null or (.transactionCount | nonnegativeInteger)) and
      (.finalizedObjects == null or (.finalizedObjects | nonnegativeInteger)) and
      (.ambiguousDeletionCount == null or (.ambiguousDeletionCount | nonnegativeInteger)) and
      (.legacyMarkerIdentity == null or
        ((.legacyMarkerIdentity | keys | sort) == ["device","inode"] and
         (.legacyMarkerIdentity.device | positiveInteger) and
         (.legacyMarkerIdentity.inode | positiveInteger))) and
      (.residuals | type == "object" and all(.[];
        (keys | sort) == ["bytes","count"] and
        (.bytes | nonnegativeInteger) and (.count | nonnegativeInteger))) and
      (.isolation | keys | sort) == (["applicationsDirectoryUntouched","bundleIdentifierValidated","currentAppBelowRunRoot","defaultUpdatesResolverUnused","relaunchExecutableInjected","rootValidated","stagedAppBelowRunRoot","updatesRootIsolated","userApplicationSupportUntouched"] | sort) and
      .schemaVersion == 1 and .runID == $runID and .scenario == $scenario and .role == $role and
      .configuration.runRoot == $root and .configuration.updatesRoot == ($root + "/Updates") and
      .configuration.workspaceRoot == ($root + "/Workspace") and
      .configuration.settingsRoot == ($root + "/Settings") and .configuration.output == $output and
      .configuration.startGate == $expectedStart and .configuration.continueGate == $expectedContinue and
      .app.bundleIdentifier == $bundle and .app.executablePath == $executable and
      .status == "success" and .error == null and .disposition == $disposition and
      (($phase == "null" and .observedPhase == null) or .observedPhase == $phase) and
      all(.sentinelSHA256[]; type == "string" and test("^[0-9a-f]{64}$")) and
      .isolation.rootValidated and .isolation.bundleIdentifierValidated and
      .isolation.updatesRootIsolated and .isolation.defaultUpdatesResolverUnused and
      .isolation.applicationsDirectoryUntouched and .isolation.userApplicationSupportUntouched
    ' "$result" >/dev/null || fail "invalid role result: $scenario/$role"
  jq -e '(keys | sort) == ["launchedProcessIdentity"]' "$launch" >/dev/null \
    || fail "invalid launch identity record: $scenario/$role"
  jq -e --slurpfile launch "$launch" --slurpfile result "$result" '
      (keys | sort) == ["exitStatus","launchedProcessIdentity","timedOut"] and
      .launchedProcessIdentity == $launch[0].launchedProcessIdentity and
      .launchedProcessIdentity == $result[0].app.processIdentity and
      .timedOut == false and
      (.exitStatus | type == "number" and . >= 0 and . <= 255 and floor == .)
    ' "$runtime" >/dev/null || fail "invalid role runtime or PID-start identity: $scenario/$role"
  if [[ "$scenario" != successfulInstall || "$role" != install ]]; then
    jq -e '.helperProcessIdentity == null and .helperExitStatus == null and
        .brokerProcessIdentity == null and .brokerExitStatus == null' "$result" >/dev/null \
      || fail "helper or broker evidence outside successful install: $scenario/$role"
  fi
  if [[ "$scenario" == interrupted* && "$role" == owner ]]; then
    jq -e '.exitStatus != 0' "$runtime" >/dev/null || fail "interrupted owner exited successfully: $scenario"
  else
    jq -e '.exitStatus == 0' "$runtime" >/dev/null || fail "role exited nonzero: $scenario/$role"
  fi
  jq -c --slurpfile runtime "$runtime" '
    {
      key: (.scenario + "." + .role),
      value: {
        pid: .app.processIdentity.pid,
        startSeconds: .app.processIdentity.startSeconds,
        startMicroseconds: .app.processIdentity.startMicroseconds,
        transactionID: .transactionID,
        transactionCount: .transactionCount,
        disposition: .disposition,
        observedPhase: .observedPhase,
        sentinelSHA256: .sentinelSHA256,
        targetProcessIdentity: .targetProcessIdentity,
        helperProcessIdentity: .helperProcessIdentity,
        helperExitStatus: .helperExitStatus,
        brokerProcessIdentity: .brokerProcessIdentity,
        brokerExitStatus: .brokerExitStatus,
        runtimeExitStatus: $runtime[0].exitStatus,
        runtimeTimedOut: $runtime[0].timedOut
      }
    }
  ' "$result" >>"$role_summary_rows"
}

role_summary_rows="$allowed_root/.role-summary-rows.$$"
: >"$role_summary_rows"
validate_role dualInstance owner transactionOwner downloading
validate_role dualInstance contender busy downloading
validate_role interruptedDownload owner transactionOwner downloading
validate_role interruptedDownload terminator terminated downloading
validate_role interruptedDownload recovery recovered downloading
validate_role interruptedStaging owner transactionOwner staging
validate_role interruptedStaging terminator terminated staging
validate_role interruptedStaging recovery recovered staging
validate_role legacySweep sweep swept null
validate_role successfulInstall install installed installing

dual_owner="$(role_result_path dualInstance owner)"
dual_contender="$(role_result_path dualInstance contender)"
jq -e --slurpfile contender "$dual_contender" '
  .transactionCount == 1 and .transactionID != null and
  $contender[0].transactionCount == 1 and $contender[0].transactionID == .transactionID and
  ($contender[0].disposition == "busy" or $contender[0].disposition == "ambiguous") and
  $contender[0].app.processIdentity != .app.processIdentity
' "$dual_owner" >/dev/null || fail 'dual-instance matrix is invalid'

validate_interrupted_pair() {
  local scenario="$1" owner terminator recovery
  owner="$(role_result_path "$scenario" owner)"
  terminator="$(role_result_path "$scenario" terminator)"
  recovery="$(role_result_path "$scenario" recovery)"
  jq -e --slurpfile term "$terminator" --slurpfile recovery "$recovery" '
    .transactionCount == 1 and .transactionID != null and
    (.sentinelSHA256 | keys | length) == 3 and
    $term[0].transactionID == .transactionID and
    $recovery[0].transactionID == .transactionID and
    $term[0].targetProcessIdentity == .app.processIdentity and
    $recovery[0].targetProcessIdentity == .app.processIdentity and
    $recovery[0].sentinelSHA256 == .sentinelSHA256 and
    ($recovery[0].finalizedObjects | type == "number" and . >= 0)
  ' "$owner" >/dev/null || fail "$scenario matrix or process-start identity is invalid"
}
validate_interrupted_pair interruptedDownload
validate_interrupted_pair interruptedStaging

legacy_result="$(role_result_path legacySweep sweep)"
legacy_accepted='["Downloads/A9913505-DCD1-47CE-A70A-D6A92D96E913","Staging/2.3.4","Staging/install-2.3.4.zsh"]'
legacy_preserved='["Downloads/B9913505-DCD1-47CE-A70A-D6A92D96E913","Downloads/E9913505-DCD1-47CE-A70A-D6A92D96E913","Downloads/F9913505-DCD1-47CE-A70A-D6A92D96E913","Downloads/d9913505-dcd1-47ce-a70a-d6a92d96e913","Downloads/nested","Staging/8.9.0","Staging/install-9.10.11.zsh","Staging/install-release.zsh","Staging/release-latest"]'
jq -e --argjson accepted "$legacy_accepted" --argjson preserved "$legacy_preserved" '
  .acceptedNames == $accepted and .preservedNames == $preserved and
  .finalizedObjects == (.acceptedNames | length) and .ambiguousDeletionCount == 0 and
  (.legacyMarkerIdentity.device > 0 and .legacyMarkerIdentity.inode > 0) and
  ((.sentinelSHA256 | keys | sort) == (.preservedNames | sort))
' "$legacy_result" >/dev/null || fail 'legacy valid-versus-ambiguous matrix is invalid'

install_result="$(role_result_path successfulInstall install)"
residual_classes='["archive","candidateLock","canonicalLock","finalizationJournal","installerScript","legacyJournal","quarantine","retiredLock","staging"]'
jq -e --argjson classes "$residual_classes" '
  .transactionCount == 1 and .transactionID != null and
  (.targetProcessIdentity | keys | sort) == ["pid","startMicroseconds","startSeconds"] and
  .targetProcessIdentity.pid > 0 and .targetProcessIdentity.startSeconds > 0 and
  .targetProcessIdentity.startMicroseconds >= 0 and .targetProcessIdentity.startMicroseconds < 1000000 and
  (.helperProcessIdentity | keys | sort) == ["pid","startMicroseconds","startSeconds"] and
  .helperProcessIdentity.pid > 0 and .helperProcessIdentity.startSeconds > 0 and
  .helperProcessIdentity.startMicroseconds >= 0 and .helperProcessIdentity.startMicroseconds < 1000000 and
  .helperExitStatus == 0 and
  (.brokerProcessIdentity | keys | sort) == ["pid","startMicroseconds","startSeconds"] and
  .brokerProcessIdentity.pid > 0 and .brokerProcessIdentity.startSeconds > 0 and
  .brokerProcessIdentity.startMicroseconds >= 0 and .brokerProcessIdentity.startMicroseconds < 1000000 and
  .brokerExitStatus == 0 and
  .brokerProcessIdentity != .helperProcessIdentity and
  ((.residuals | keys | sort) == $classes) and
  all(.residuals[]; (keys | sort) == ["bytes","count"] and .count == 0 and .bytes == 0) and
  .isolation.currentAppBelowRunRoot and .isolation.stagedAppBelowRunRoot and
  .isolation.relaunchExecutableInjected
' "$install_result" >/dev/null || fail 'successful-install residual or isolation evidence is invalid'
helper_identity="$(jq -c '.helperProcessIdentity' "$install_result")"
helper_pid="$(jq -er '.helperProcessIdentity.pid' "$install_result")"
live_helper_identity="$(process_identity_json "$helper_pid" 2>/dev/null || true)"
if [[ -n "$live_helper_identity" ]] && jq -ne \
  --argjson live "$live_helper_identity" --argjson expected "$helper_identity" \
  '$live == $expected' >/dev/null; then
  fail 'exact successful-install helper still exists'
fi
broker_identity="$(jq -c '.brokerProcessIdentity' "$install_result")"
broker_pid="$(jq -er '.brokerProcessIdentity.pid' "$install_result")"
live_broker_identity="$(process_identity_json "$broker_pid" 2>/dev/null || true)"
if [[ -n "$live_broker_identity" ]] && jq -ne \
  --argjson live "$live_broker_identity" --argjson expected "$broker_identity" \
  '$live == $expected' >/dev/null; then
  fail 'exact successful-install broker still exists'
fi

marker_authority="$matrix_root/.marker-authority.$$"
: >"$marker_authority"
for scenario in dualInstance interruptedDownload interruptedStaging legacySweep successfulInstall; do
  manifest="$matrix_root/$scenario.json"
  run_id="$(jq -er '.runID' "$manifest")"
  root="$(jq -er '.runRoot' "$manifest")"
  require_marker "$run_id" "$root"
  print -r -- "$scenario|$run_id|$root|$(marker_identity "$root/.nusto-d5-evidence-root")" >>"$marker_authority"
done

role_summary="$allowed_root/.role-summary.$$"
jq -s 'from_entries' "$role_summary_rows" >"$role_summary"
install_counts="$allowed_root/.install-counts.$$"
jq '.residuals | with_entries(.value = .value.count)' "$install_result" >"$install_counts"

timestamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
runner_command='scripts/perf/nusto_d5_update_evidence.sh docs/superpowers/evidence/2026-07-11-nusto-update-cleanup.json'
cleanup_direct_children || fail 'exact process-tree cleanup failed before publication'

if [[ "$test_mode" == 0 ]]; then
  while IFS= read -r line; do
    pid="${line%% *}"
    command="${line#* }"
    [[ "$command" == "$executable" || "$command" == "$executable "* ]] \
      && fail "evidence app process remains: $pid"
  done < <(ps -axo pid=,command= | sed 's/^[[:space:]]*//')
  ! mount | grep -F -- "$allowed_root" >/dev/null || fail 'evidence mount remains'
fi

# Prove every later deletion target while all diagnostics are still present.  The
# same identities are checked again at the actual relative deletion boundary.
while IFS='|' read -r scenario run_id root identity; do
  require_marker "$run_id" "$root" "$identity"
done <"$marker_authority"
(
  cd "$runs_root"
  [[ "$(pwd -P)" == "$runs_root" ]] || fail 'runs root changed before cleanup audit'
  while IFS='|' read -r scenario run_id root identity; do
    [[ -d "$run_id" && ! -L "$run_id" && "$(stat -f '%u' "$run_id")" == "$(id -u)" ]] \
      || fail "relative run root authority is invalid: $scenario"
    marker="$run_id/.nusto-d5-evidence-root"
    [[ -f "$marker" && ! -L "$marker" && "$(stat -f '%d:%i' "$marker")" == "$identity" \
      && "$(stat -f '%u' "$marker")" == "$(id -u)" && "$(stat -f '%z' "$marker")" == 36 \
      && "$(<"$marker")" == "$run_id" ]] \
      || fail "relative run marker authority changed: $scenario"
  done <"$marker_authority"
)
[[ -f "$driver_marker" && ! -L "$driver_marker" \
  && "$(stat -f '%d:%i' "$driver_marker")" == "$driver_marker_identity" \
  && "$(stat -f '%u' "$driver_marker")" == "$(id -u)" \
  && "$(stat -f '%z' "$driver_marker")" == 40 \
  && "$(<"$driver_marker")" == "$build_commit" ]] || fail 'driver marker changed before cleanup audit'
(
  cd "$allowed_root"
  matrix_leaf="${matrix_root:t}"
  [[ -d "$matrix_leaf" && ! -L "$matrix_leaf" ]] || fail 'relative driver root authority is invalid'
  marker="$matrix_leaf/.nusto-d5-driver-root"
  [[ -f "$marker" && ! -L "$marker" && "$(stat -f '%d:%i' "$marker")" == "$driver_marker_identity" \
    && "$(stat -f '%z' "$marker")" == 40 && "$(<"$marker")" == "$build_commit" ]] \
    || fail 'relative driver marker authority changed'
)

inject_test_state_drift first
require_final_state_binding 'temporary evidence construction'

umask 077
evidence_tmp="$(mktemp "${evidence_path:h}/.${evidence_path:t}.d5-tmp.XXXXXX")" \
  || fail 'could not create exclusive temporary evidence'
regular_owned_file "$evidence_tmp" || fail 'temporary evidence authority is invalid'
evidence_backup="$(mktemp "${evidence_path:h}/.${evidence_path:t}.d5-backup.XXXXXX")" \
  || fail 'could not create exclusive evidence backup'
regular_owned_file "$evidence_backup" || fail 'evidence backup authority is invalid'
cp -p "$evidence_path" "$evidence_backup"
evidence_backup_identity="$(stat -f '%d:%i' "$evidence_backup")"
evidence_backup_sha256="$(shasum -a 256 "$evidence_backup" | awk '{print $1}')"
[[ "$evidence_backup_sha256" == "$evidence_sha256" ]] \
  || fail 'evidence backup does not match the bound target'
jq \
  --arg buildCommit "$build_commit" --arg bundleIdentifier "$bundle_id" \
  --arg executableSHA256 "$executable_sha256" --arg timestamp "$timestamp" \
  --arg runnerCommand "$runner_command" --arg allowedRoot "$allowed_root" \
  --arg builtApp "$app" --arg executable "$executable" \
  --slurpfile roles "$role_summary" --slurpfile installCounts "$install_counts" \
  '.buildCommit = $buildCommit |
   .bundleIdentifier = $bundleIdentifier |
   .executableSHA256 = $executableSHA256 |
   .dualInstanceTransactions = 1 |
   .interruptedDownloadTermination = "pass" |
   .interruptedStagingTermination = "pass" |
   .legacySweepMatrix = "pass" |
   .ambiguousOwnershipDeletes = 0 |
   .successfulInstallResidualBytes = 0 |
   .successfulInstallResidualPathCounts = $installCounts[0] |
   .isolationAssertions = {
      root: $allowedRoot, bundleIdentifier: $bundleIdentifier,
      builtApp: $builtApp, executable: $executable,
      currentAndStagedAppsBelowRunRoots: true,
      relaunchExecutable: "/usr/bin/true",
      applicationsDirectoryUntouched: true,
      userApplicationSupportUntouched: true
   } |
   .manualEvidence = {
      status: "pass", runnerCommand: $runnerCommand, timestamp: $timestamp,
      scenarios: $roles[0]
   }' "$evidence_path" >"$evidence_tmp"

if [[ "$test_mode" == 1 && "${NUSTO_D5_TEST_CORRUPT_TEMP_EVIDENCE:-0}" == 1 ]]; then
  jq '.successfulInstallResidualPathCounts.archive = 1' "$evidence_tmp" >"$evidence_tmp.corrupt"
  mv "$evidence_tmp.corrupt" "$evidence_tmp"
fi

if [[ "$test_mode" == 1 ]]; then
  NUSTO_VALIDATE_REPO_ROOT="$repo_root" \
    NUSTO_VALIDATE_UPDATE_EVIDENCE_ONLY="$evidence_tmp" \
    "$script_repo_root/scripts/perf/validate_nusto_program_evidence.sh" >/dev/null \
    || fail 'temporary evidence failed complete validation'
else
  NUSTO_VALIDATE_UPDATE_EVIDENCE_ONLY="$evidence_tmp" \
    "$repo_root/scripts/perf/validate_nusto_program_evidence.sh" >/dev/null \
    || fail 'temporary evidence failed complete validation'
fi

inject_test_state_drift final
require_final_state_binding 'atomic publication'

atomic_publish_evidence() {
  local candidate_identity candidate_sha256
  if [[ "$test_mode" == 1 && "${NUSTO_D5_TEST_FAIL_ATOMIC_PUBLISH:-0}" == 1 ]]; then
    return 1
  fi
  candidate_identity="$(stat -f '%d:%i' "$evidence_tmp")"
  candidate_sha256="$(shasum -a 256 "$evidence_tmp" | awk '{print $1}')"
  mv -f "$evidence_tmp" "$evidence_path" || return 1
  evidence_tmp=''
  if ! file_matches_binding "$evidence_path" "$candidate_identity" "$candidate_sha256"; then
    print -u2 -- 'D5 evidence published evidence CAS mismatch immediately after rename'
    return 1
  fi
  published_evidence_identity="$candidate_identity"
  published_evidence_sha256="$candidate_sha256"
  evidence_published=1
}

atomic_publish_evidence || fail 'atomic evidence publication failed'

inject_post_publish_concurrency() {
  local replacement
  if [[ "$test_mode" == 1 && "${NUSTO_D5_TEST_REPLACE_EVIDENCE_AFTER_PUBLISH:-0}" == 1 ]]; then
    replacement="$matrix_root/concurrent-evidence.json"
    jq '. + {concurrentD5Evidence:true}' "$evidence_path" >"$replacement"
    mv -f "$replacement" "$evidence_path"
  fi
  if [[ "$test_mode" == 1 && "${NUSTO_D5_TEST_SWAP_BACKUP_AFTER_PUBLISH:-0}" == 1 ]]; then
    replacement="$matrix_root/concurrent-backup"
    print -n concurrent-backup >"$replacement"
    mv -f "$replacement" "$evidence_backup"
    print -n -- "$evidence_backup" >"$matrix_root/concurrent-backup.path"
  fi
}

inject_post_publish_concurrency
file_matches_binding "$evidence_path" "$published_evidence_identity" "$published_evidence_sha256" \
  || fail 'published evidence CAS mismatch before cleanup'
file_matches_binding "$evidence_backup" "$evidence_backup_identity" "$evidence_backup_sha256" \
  || fail 'evidence backup CAS mismatch before cleanup'

if [[ "$test_mode" == 1 && "${NUSTO_D5_TEST_MUTATE_MARKER_BEFORE_CLEANUP:-0}" == 1 ]]; then
  first_root="$(jq -er '.runRoot' "$matrix_root/dualInstance.json")"
  print -n WRONG >"$first_root/.nusto-d5-evidence-root"
fi

transactional_cleanup_diagnostics() {
  local rename_fail="${NUSTO_D5_TEST_FAIL_CLEANUP_RENAME_AT:-0}"
  local audit_fail="${NUSTO_D5_TEST_FAIL_CLEANUP_AUDIT_AT:-0}"
  local count=0 stage_failed=0 saved_cwd="$PWD" staging_leaf staged marker
  local scenario run_id root identity index
  [[ "$rename_fail" == <-> && "$rename_fail" -ge 0 && "$rename_fail" -le 6 ]] \
    || fail 'invalid synthetic cleanup rename failure index'
  [[ "$audit_fail" == <-> && "$audit_fail" -ge 0 && "$audit_fail" -le 6 ]] \
    || fail 'invalid synthetic cleanup audit failure index'

  cleanup_runs_staging="$(mktemp -d "$runs_root/.d5-cleanup.XXXXXX")" \
    || fail 'could not create run-root cleanup staging'
  cleanup_matrix_staging="$(mktemp -d "$allowed_root/.d5-matrix-cleanup.XXXXXX")" \
    || fail 'could not create matrix cleanup staging'
  cleanup_runs_staging_identity="$(stat -f '%d:%i' "$cleanup_runs_staging")"
  cleanup_matrix_staging_identity="$(stat -f '%d:%i' "$cleanup_matrix_staging")"
  [[ ! -L "$cleanup_runs_staging" && ! -L "$cleanup_matrix_staging" \
    && "$(stat -f '%u' "$cleanup_runs_staging")" == "$(id -u)" \
    && "$(stat -f '%u' "$cleanup_matrix_staging")" == "$(id -u)" ]] \
    || fail 'cleanup staging authority is invalid'
  cleanup_transaction_active=1

  cd "$runs_root"
  [[ "$(pwd -P)" == "$runs_root" ]] || fail 'runs root changed before transactional cleanup'
  staging_leaf="${cleanup_runs_staging:t}"
  if [[ "$test_mode" == 1 && "${NUSTO_D5_TEST_SWAP_RUNS_BEFORE_CLEANUP:-0}" == 1 ]]; then
    mv ../runs ../runs.displaced.$$
    mkdir ../runs-swap-control.$$
    print -n sentinel >../runs-swap-control.$$/sentinel
    ln -s "runs-swap-control.$$" ../runs
  fi
  while IFS='|' read -r scenario run_id root identity; do
    (( ++count ))
    if [[ "$rename_fail" == "$count" ]]; then
      print -u2 -- "D5 evidence injected cleanup rename failure at $count"
      stage_failed=1
      break
    fi
    marker="$run_id/.nusto-d5-evidence-root"
    if [[ ! -d "$run_id" || -L "$run_id" || "$(stat -f '%u' "$run_id")" != "$(id -u)" \
      || ! -f "$marker" || -L "$marker" || "$(stat -f '%d:%i' "$marker")" != "$identity" \
      || "$(stat -f '%u' "$marker")" != "$(id -u)" || "$(stat -f '%z' "$marker")" != 36 \
      || "$(<"$marker")" != "$run_id" ]]; then
      print -u2 -- "D5 evidence relative run authority changed before staging: $scenario"
      stage_failed=1
      break
    fi
    mv "$run_id" "$staging_leaf/$run_id" || {
      print -u2 -- "D5 evidence run-root staging rename failed: $scenario"
      stage_failed=1
      break
    }
    cleanup_original_roots+=("$runs_root/$run_id")
    cleanup_staged_roots+=("$cleanup_runs_staging/$run_id")
    cleanup_run_marker_identities[$run_id]="$identity"
  done <"$marker_authority"
  if [[ "$test_mode" == 1 && "${NUSTO_D5_TEST_SWAP_RUNS_BEFORE_CLEANUP:-0}" == 1 ]]; then
    [[ "$(<../runs-swap-control.$$/sentinel)" == sentinel ]] \
      || fail 'runs parent swap redirected transactional staging'
    unlink ../runs
    rm ../runs-swap-control.$$/sentinel
    rmdir ../runs-swap-control.$$
    mv ../runs.displaced.$$ ../runs
  fi
  cd "$saved_cwd"
  [[ "$stage_failed" == 0 ]] || fail 'transactional run-root staging failed'

  (( ++count ))
  [[ "$rename_fail" != "$count" ]] || fail "injected matrix cleanup rename failure at $count"
  staged="$cleanup_matrix_staging/matrix"
  staged_matrix_has_authority "$matrix_root" || fail 'matrix authority changed before staging'
  mv "$matrix_root" "$staged" || fail 'matrix staging rename failed'
  cleanup_staged_matrix="$staged"

  count=0
  for (( index=1; index <= ${#cleanup_staged_roots[@]}; index++ )); do
    (( ++count ))
    [[ "$audit_fail" != "$count" ]] || fail "injected cleanup audit failure at $count"
    root="${cleanup_original_roots[$index]}"
    staged="${cleanup_staged_roots[$index]}"
    run_id="${root:t}"
    identity="${cleanup_run_marker_identities[$run_id]}"
    staged_run_has_authority "$run_id" "$staged" "$identity" \
      || fail "staged run-root audit failed: $run_id"
    [[ ! -e "$root" ]] || fail "original run root reappeared during staged audit: $run_id"
  done
  (( ++count ))
  [[ "$audit_fail" != "$count" ]] || fail "injected matrix cleanup audit failure at $count"
  staged_matrix_has_authority "$cleanup_staged_matrix" || fail 'staged matrix audit failed'
  [[ ! -e "$matrix_root" ]] || fail 'original matrix reappeared during staged audit'
  file_matches_binding "$evidence_path" "$published_evidence_identity" "$published_evidence_sha256" \
    || fail 'published evidence CAS mismatch at cleanup commit point'
  file_matches_binding "$evidence_backup" "$evidence_backup_identity" "$evidence_backup_sha256" \
    || fail 'evidence backup CAS mismatch at cleanup commit point'

  [[ "$(stat -f '%d:%i' "$cleanup_runs_staging")" == "$cleanup_runs_staging_identity" ]] \
    || fail "committed run cleanup staging changed: $cleanup_runs_staging"
  [[ "$(stat -f '%d:%i' "$cleanup_matrix_staging")" == "$cleanup_matrix_staging_identity" ]] \
    || fail "committed matrix cleanup staging changed: $cleanup_matrix_staging"
  cleanup_transaction_committed=1
  cleanup_transaction_active=0
  rm -rf -- "$cleanup_runs_staging" || fail "committed run cleanup failed; diagnostics remain at $cleanup_runs_staging"
  rm -rf -- "$cleanup_matrix_staging" || fail "committed matrix cleanup failed; diagnostics remain at $cleanup_matrix_staging"
  cleanup_runs_staging=''
  cleanup_matrix_staging=''
  cleanup_staged_matrix=''
  marker_authority=''
  [[ -z "$(find "$runs_root" -mindepth 1 -maxdepth 1 -print -quit)" ]] || fail 'run root audit failed'
  [[ ! -e "$matrix_root" ]] || fail 'driver matrix audit failed'
}

transactional_cleanup_diagnostics

rm -f "$role_summary" "$role_summary_rows" "$install_counts"
remove_bound_evidence_backup || fail 'bound evidence backup cleanup failed'
evidence_published=0
cleanup_disarmed=1
trap - EXIT INT TERM

print -- "D5 isolated evidence passed: $evidence_path"
