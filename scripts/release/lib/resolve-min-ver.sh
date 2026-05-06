#!/usr/bin/env bash
# Usage: resolve-min-ver.sh
# Prints the resolved min_supported_version to stdout.
# Resolution order (Q4=b→a→error):
#   1. NUSTO_RELEASE_MIN_VER env override
#   2. GET ${publish.endpoint}/api/v1/releases/latest with bearer (3s timeout)
#   3. .release/state.json's lastMinSupportedVersion
#   4. error: ask user to set explicitly via env

source "$(dirname "$0")/log.sh"

cd "$(repo_root)"

# Step 1: explicit env override always wins
if [[ -n "${NUSTO_RELEASE_MIN_VER:-}" ]]; then
  printf "%s\n" "$NUSTO_RELEASE_MIN_VER"
  exit 0
fi

# Step 2: try server
ENDPOINT=$(read_cred .publish.endpoint)
TOKEN=$(read_cred .publish.token)
URL="${ENDPOINT}/api/v1/releases/latest?platform=macos&arch=universal&channel=stable"

resp=$(curl -sS --max-time 3 -H "Authorization: Bearer $TOKEN" "$URL" 2>/dev/null || true)
if [[ -n "$resp" ]]; then
  ok=$(jq -r '.ok // false' <<< "$resp")
  if [[ "$ok" == "true" ]]; then
    mv=$(jq -r '.data.min_supported_version // empty' <<< "$resp")
    if [[ -n "$mv" ]]; then
      log_info "resolved min_supported_version=$mv from server"
      printf "%s\n" "$mv"
      exit 0
    fi
  fi
fi
log_warn "server did not return a min_supported_version (unreachable or empty)"

# Step 3: try local cache
if [[ -f .release/state.json ]]; then
  mv=$(jq -r '.lastMinSupportedVersion // empty' .release/state.json)
  if [[ -n "$mv" ]]; then
    log_info "resolved min_supported_version=$mv from .release/state.json"
    printf "%s\n" "$mv"
    exit 0
  fi
fi

# Step 4: fail loud
die "could not resolve min_supported_version. Re-run with NUSTO_RELEASE_MIN_VER=<x.y.z> set in env, or first publish a release while the server is reachable."
