#!/usr/bin/env bash
# Shared logging + retry + cred helpers for release scripts.
# Source this file at the top of every release script:
#   source "$(dirname "$0")/lib/log.sh"

set -euo pipefail

# ANSI colors (only when stderr is a TTY)
if [[ -t 2 ]]; then
  _C_INFO=$'\033[36m'    # cyan
  _C_WARN=$'\033[33m'    # yellow
  _C_ERROR=$'\033[31m'   # red
  _C_OK=$'\033[32m'      # green
  _C_RESET=$'\033[0m'
else
  _C_INFO=""; _C_WARN=""; _C_ERROR=""; _C_OK=""; _C_RESET=""
fi

log_info()  { printf "%s[release]%s %s\n"  "$_C_INFO"  "$_C_RESET" "$*" >&2; }
log_warn()  { printf "%s[warn]%s %s\n"     "$_C_WARN"  "$_C_RESET" "$*" >&2; }
log_error() { printf "%s[error]%s %s\n"    "$_C_ERROR" "$_C_RESET" "$*" >&2; }
log_ok()    { printf "%s[ok]%s %s\n"       "$_C_OK"    "$_C_RESET" "$*" >&2; }

die() { log_error "$*"; exit 1; }

# retry <max-attempts> <initial-backoff-seconds> -- <command...>
# Backoff doubles each attempt: e.g. 5, 10, 20, 40, ...
retry() {
  local max="$1"; local backoff="$2"; shift 2
  if [[ "${1:-}" == "--" ]]; then shift; fi
  [[ $# -gt 0 ]] || die "retry: no command given"
  local attempt=1
  while true; do
    if "$@"; then return 0; fi
    if (( attempt >= max )); then return 1; fi
    log_warn "attempt $attempt/$max failed; retrying in ${backoff}s"
    sleep "$backoff"
    backoff=$(( backoff * 2 ))
    attempt=$(( attempt + 1 ))
  done
}

# read_cred <jq-path>
# Reads a value from .release/credentials.json. Aborts if missing.
# Example: read_cred .publish.endpoint
read_cred() {
  local key="$1"
  local creds_file=".release/credentials.json"
  [[ -f "$creds_file" ]] || die "missing $creds_file (run 'cp .release/credentials.example.json .release/credentials.json' and fill it in)"
  local value
  value=$(jq -r "$key // empty" "$creds_file")
  [[ -n "$value" && "$value" != *"<"* && "$value" != *">"* ]] || die "missing required field $key in $creds_file"
  printf "%s" "$value"
}

# github_repo: prints OWNER/REPO from env or .release/credentials.json.
github_repo() {
  if [[ -n "${NUSTO_GITHUB_REPOSITORY:-}" ]]; then
    printf "%s" "$NUSTO_GITHUB_REPOSITORY"
    return
  fi
  read_cred .github.repository
}

# repo_root: prints the absolute path to the nusto repo root.
repo_root() { git rev-parse --show-toplevel; }

# notary_submit_wait <artifact> <output-json> <label>
# Apple/S3 upload routing can fail differently across networks. Try S3
# acceleration first, then fall back to the regional S3 path before aborting.
notary_submit_wait() {
  local artifact="$1"
  local output_json="$2"
  local label="${3:-notary}"

  rm -f "$output_json"
  log_info "[$label] submitting with S3 acceleration"
  if xcrun notarytool submit "$artifact" \
       --keychain-profile "nusto-notary" \
       --s3-acceleration \
       --wait \
       --output-format json \
       > "$output_json"; then
    return 0
  fi

  log_warn "[$label] S3 acceleration path failed; retrying without S3 acceleration"
  rm -f "$output_json"
  if xcrun notarytool submit "$artifact" \
       --keychain-profile "nusto-notary" \
       --no-s3-acceleration \
       --wait \
       --output-format json \
       > "$output_json"; then
    return 0
  fi

  return 1
}
