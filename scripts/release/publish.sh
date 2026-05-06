#!/usr/bin/env bash
# Usage: publish.sh <version>
# Posts release record to the nusto-remote server. Updates .release/state.json
# on success.

source "$(dirname "$0")/lib/log.sh"

VERSION="${1:?usage: publish.sh <version>}"
cd "$(repo_root)"

DIR="dist/release/${VERSION}"
UPLOAD_RESULT="${DIR}/upload-result.json"
NOTES_FILE="${DIR}/notes.md"

[[ -f "$UPLOAD_RESULT" ]] || die "$UPLOAD_RESULT missing — run upload-github.sh first"
[[ -f "$NOTES_FILE" ]] || die "$NOTES_FILE missing — run notes.sh first"

ENDPOINT=$(read_cred .publish.endpoint)
TOKEN=$(read_cred .publish.token)

URL=$(jq -r '.zip.url' "$UPLOAD_RESULT")
SHA=$(jq -r '.zip.sha256' "$UPLOAD_RESULT")
[[ -n "$URL" && "$URL" != "null" ]] || die "upload-result.json missing zip.url"
[[ "$SHA" =~ ^[0-9a-f]{64}$ ]] || die "upload-result.json zip.sha256 invalid: $SHA"

NOTES=$(cat "$NOTES_FILE")
MIN_VER=$(./scripts/release/lib/resolve-min-ver.sh)
CHANNEL="${NUSTO_RELEASE_CHANNEL:-stable}"

BODY=$(jq -n \
  --arg v "$VERSION" \
  --arg url "$URL" \
  --arg sha "$SHA" \
  --arg n "$NOTES" \
  --arg mv "$MIN_VER" \
  --arg ch "$CHANNEL" \
  '{platform:"macos", arch:"universal", channel:$ch, version:$v,
    download_url:$url, sha256:$sha, notes:$n,
    min_supported_version:$mv, mandatory:false}')

log_info "POST $ENDPOINT/api/v1/releases (channel=$CHANNEL min_ver=$MIN_VER)"

RESP_FILE=$(mktemp)
trap 'rm -f "$RESP_FILE"' EXIT

http_code=$(curl -sS -X POST "$ENDPOINT/api/v1/releases" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -o "$RESP_FILE" \
  -w "%{http_code}" \
  -d "$BODY") || die "curl failed (network unreachable?)"

case "$http_code" in
  200)
    log_ok "publish 200"
    ;;
  409)
    log_warn "409 duplicate — checking if local matches server record"
    EXISTING=$(curl -sS --max-time 3 -H "Authorization: Bearer $TOKEN" \
      "$ENDPOINT/api/v1/releases/latest?platform=macos&arch=universal&channel=$CHANNEL" 2>/dev/null || echo "{}")
    e_sha=$(jq -r '.data.sha256 // empty' <<< "$EXISTING")
    e_url=$(jq -r '.data.download_url // empty' <<< "$EXISTING")
    if [[ "$e_sha" == "$SHA" && "$e_url" == "$URL" ]]; then
      log_ok "duplicate matches local artifact — treating as success"
    else
      log_error "duplicate mismatch:"
      log_error "  local sha=$SHA url=$URL"
      log_error "  server sha=$e_sha url=$e_url"
      die "publish aborted; investigate manually"
    fi
    ;;
  401)
    cat "$RESP_FILE" >&2
    die "401 — check publish.token in .release/credentials.json"
    ;;
  400)
    cat "$RESP_FILE" >&2
    die "400 — server rejected body (see above)"
    ;;
  503)
    die "503 — server has no NUSTO_RELEASE_PUBLISH_TOKEN env set"
    ;;
  5*)
    cat "$RESP_FILE" >&2
    die "$http_code — server error"
    ;;
  *)
    cat "$RESP_FILE" >&2
    die "unexpected $http_code"
    ;;
esac

# Update .release/state.json
PUBLISHED_AT=$(jq -r '.data.published_at // ""' "$RESP_FILE")
RELEASE_ID=$(jq -r '.data.id // ""' "$RESP_FILE")
BUILD=$(grep -m1 "CURRENT_PROJECT_VERSION" nusto.xcodeproj/project.pbxproj | sed -E 's/.*= ([^;]+);/\1/' | tr -d ' ')

mkdir -p .release
STATE_TMP=$(mktemp)
jq -n \
  --arg ver "$VERSION" \
  --arg b "$BUILD" \
  --arg ch "$CHANNEL" \
  --arg mv "$MIN_VER" \
  --arg id "$RELEASE_ID" \
  --arg url "$URL" \
  --arg sha "$SHA" \
  --arg pa "$PUBLISHED_AT" \
  '{lastVersion:$ver, lastBuild:($b|tonumber), lastChannel:$ch,
    lastMinSupportedVersion:$mv, lastReleaseId:$id, lastDownloadUrl:$url,
    lastSha256:$sha, lastPublishedAt:$pa}' \
  > "$STATE_TMP"
mv "$STATE_TMP" .release/state.json
log_ok "wrote .release/state.json"
