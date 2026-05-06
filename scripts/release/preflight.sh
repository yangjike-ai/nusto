#!/usr/bin/env bash
# Usage: preflight.sh [<expected-version>]
# Runs all 12 preflight checks. Exits non-zero on any hard failure.
# Soft warnings (server unreachable, residual artifacts) print but don't abort.

source "$(dirname "$0")/lib/log.sh"

EXPECTED_VERSION="${1:-}"
cd "$(repo_root)"

# 1. PWD is repo root
[[ -f project.yml && -d nusto.xcodeproj ]] \
  || die "[1] not in nusto repo root"
log_ok "[1] repo root"

# 2. branch is main/master unless explicitly overridden
branch=$(git rev-parse --abbrev-ref HEAD)
expected_branch="${NUSTO_RELEASE_BRANCH:-}"
if [[ -n "$expected_branch" ]]; then
  [[ "$branch" == "$expected_branch" ]] || die "[2] on branch $branch, expected $expected_branch"
else
  [[ "$branch" == "main" || "$branch" == "master" ]] || die "[2] on branch $branch, expected main or master (override with NUSTO_RELEASE_BRANCH)"
fi
log_ok "[2] on $branch"

# 3. working tree clean OR only yml/pbxproj dirty
violations=()
while IFS= read -r line; do
  [[ -z "$line" ]] && continue
  # `git status --porcelain` columns: XY <space> <path>
  path="${line:3}"
  if [[ "$path" != "project.yml" && "$path" != "nusto.xcodeproj/project.pbxproj" ]]; then
    violations+=("$path")
  fi
done < <(git status --porcelain)

if (( ${#violations[@]} > 0 )); then
  log_error "[3] working tree has unexpected modifications:"
  for v in "${violations[@]}"; do log_error "      $v"; done
  die "[3] commit or stash unrelated changes first"
fi

if [[ -n "$(git status --porcelain)" ]]; then
  log_warn "[3] yml/pbxproj are dirty (residual from prior bump?)"
else
  log_ok "[3] working tree clean"
fi

# 4. fetch + not behind
git fetch origin >/dev/null 2>&1 || die "[4] git fetch failed (network or auth?)"
local_sha=$(git rev-parse HEAD)
remote_ref="origin/$branch"
git rev-parse --verify "$remote_ref" >/dev/null 2>&1 || die "[4] $remote_ref not found"
remote_sha=$(git rev-parse "$remote_ref")
behind=$(git rev-list --count "$local_sha..$remote_sha")
(( behind == 0 )) || die "[4] local $branch is $behind commit(s) behind $remote_ref; pull --rebase first"
log_ok "[4] up to date with $remote_ref"

# 5. xcodegen
command -v xcodegen >/dev/null || die "[5] xcodegen not on PATH (brew install xcodegen)"
log_ok "[5] xcodegen present"

# 6. Developer ID Application cert
security find-identity -p codesigning -v 2>/dev/null | grep -q "Developer ID Application" \
  || die "[6] Developer ID Application certificate not found in keychain (see docs/release-setup.md)"
log_ok "[6] Developer ID cert present"

# 7. notary keychain profile
xcrun notarytool history --keychain-profile "nusto-notary" >/dev/null 2>&1 \
  || die "[7] keychain profile 'nusto-notary' missing or invalid (see docs/release-setup.md)"
log_ok "[7] nusto-notary profile valid"

# 8. credentials.json
CREDS=".release/credentials.json"
if [[ ! -f "$CREDS" ]]; then
  if [[ -f .release/credentials.example.json ]]; then
    cp .release/credentials.example.json "$CREDS"
    chmod 600 "$CREDS"
    log_warn "[8] credentials.json not found; created from example"
    die "[8] fill in $CREDS (github.repository + publish.token) and re-run"
  else
    die "[8] $CREDS missing and example not available"
  fi
fi
for path in .apple.teamId .github.repository .publish.endpoint .publish.token; do
  v=$(jq -r "$path // empty" "$CREDS")
  [[ -n "$v" && "$v" != *"<"* && "$v" != *">"* ]] \
    || die "[8] $path missing or still a placeholder in $CREDS"
done
team_id=$(jq -r '.apple.teamId' "$CREDS")
[[ "$team_id" =~ ^[A-Z0-9]{10}$ ]] \
  || die "[8] .apple.teamId must look like a 10-character Apple Team ID (got $team_id)"
repo=$(jq -r '.github.repository' "$CREDS")
[[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] \
  || die "[8] .github.repository must be OWNER/REPO (got $repo)"
log_ok "[8] credentials.json complete"

# Hard-fail if endpoint is http:// (Release builds require https) — warn only, don't abort
endpoint=$(jq -r '.publish.endpoint' "$CREDS")
if [[ "$endpoint" == http://* ]]; then
  log_warn "[8b] publish.endpoint is http:// — Release builds enforce https in project.yml"
  log_warn "      Use ngrok ('ngrok http 3000') or a deployed https URL before running build.sh."
  log_warn "      preflight will not abort here, but build.sh will fail in step 3.1."
fi

# 9. GitHub CLI
command -v gh >/dev/null || die "[9] GitHub CLI not on PATH (brew install gh)"
gh auth status -h github.com >/dev/null 2>&1 || die "[9] gh is not authenticated (run 'gh auth login')"
gh repo view "$repo" >/dev/null 2>&1 || die "[9] gh cannot access $repo"
log_ok "[9] gh can access $repo"

# 10. disk space (>= 1 GB)
avail_kb=$(df -k dist 2>/dev/null | awk 'NR==2 {print $4}') || true
[[ -z "$avail_kb" ]] && avail_kb=$(df -k . | awk 'NR==2 {print $4}')
(( avail_kb >= 1000000 )) || die "[10] less than 1 GB free in dist/ volume"
log_ok "[10] disk: $((avail_kb / 1024)) MB free"

# 11. server reachable + endpoints live (soft)
TOKEN=$(jq -r '.publish.token' "$CREDS")
LATEST_URL="$endpoint/api/v1/releases/latest?platform=macos&arch=universal&channel=stable"
PROBE_RESP=$(mktemp)
PROBE_CODE=$(curl -sS --max-time 3 -H "Authorization: Bearer $TOKEN" \
  -o "$PROBE_RESP" -w "%{http_code}" "$LATEST_URL" 2>/dev/null || echo "000")

case "$PROBE_CODE" in
  200)
    log_ok "[11] server reachable at $endpoint (/releases/latest live)"
    ;;
  401)
    log_warn "[11] server reachable but rejected our token — check .publish.token in $CREDS"
    ;;
  404)
    log_warn "[11] server reachable but /releases/latest is 404 — server is running pre-Phase-A code; redeploy needed before Phase 8"
    ;;
  503)
    log_warn "[11] server reachable but /releases/latest returned 503 — NUSTO_RELEASE_PUBLISH_TOKEN env not set on server"
    ;;
  000)
    log_warn "[11] server unreachable at $endpoint (network or DNS failure; publish phase will fail)"
    ;;
  *)
    log_warn "[11] server returned unexpected $PROBE_CODE for /releases/latest at $endpoint"
    ;;
esac
rm -f "$PROBE_RESP"

# 12. residual artifacts
if [[ -n "$EXPECTED_VERSION" ]]; then
  RESIDUAL_DIR="dist/release/${EXPECTED_VERSION}"
  if [[ -d "$RESIDUAL_DIR" ]]; then
    log_warn "[12] residual artifacts exist at $RESIDUAL_DIR — build.sh will reuse where idempotent"
  fi
fi

log_ok "preflight passed"
