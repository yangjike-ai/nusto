#!/usr/bin/env bash
# Usage: publish-marketing.sh <slot> [<file>]
# If <file> is provided, runs upload-marketing.mjs first.

set -euo pipefail
source "$(dirname "$0")/lib/log.sh"
cd "$(repo_root)"

SLOT="${1:?usage: publish-marketing.sh <slot> [<file>]}"
FILE="${2:-}"

VALID="hero atlas context quota remote"
[[ " $VALID " == *" $SLOT "* ]] || die "invalid slot: $SLOT (expected one of: $VALID)"

DIR="dist/marketing"
RESULT="$DIR/upload-result.json"

if [[ -n "$FILE" ]]; then
  log_info "uploading $SLOT from $FILE"
  node scripts/release/upload-marketing.mjs "$SLOT" "$FILE"
fi

[[ -f "$RESULT" ]] || die "$RESULT missing — run upload-marketing.mjs first"

ENDPOINT=$(read_cred .publish.endpoint)
TOKEN=$(read_cred .publish.token)

URL=$(jq -r --arg s "$SLOT" '.[$s].url // empty' "$RESULT")
SHA=$(jq -r --arg s "$SLOT" '.[$s].sha256 // empty' "$RESULT")
W=$(jq -r --arg s "$SLOT" '.[$s].width // empty' "$RESULT")
H=$(jq -r --arg s "$SLOT" '.[$s].height // empty' "$RESULT")
VER=$(jq -r --arg s "$SLOT" '.[$s].versionAtCapture // empty' "$RESULT")

[[ -n "$URL" ]] || die "$RESULT missing $SLOT.url — run upload-marketing.mjs first"
[[ "$SHA" =~ ^[0-9a-f]{64}$ ]] || die "$RESULT $SLOT.sha256 invalid: $SHA"

BODY=$(jq -n \
  --arg slot "$SLOT" \
  --arg url "$URL" \
  --arg sha "$SHA" \
  --argjson w "${W:-null}" \
  --argjson h "${H:-null}" \
  --arg ver "$VER" \
  '{slot: $slot, url: $url, sha256: $sha} +
   (if $w != null then {width: $w} else {} end) +
   (if $h != null then {height: $h} else {} end) +
   (if $ver != "" then {version_at_capture: $ver} else {} end)')

log_info "POST $ENDPOINT/api/v1/marketing-assets/upsert (slot=$SLOT)"

RESP_FILE=$(mktemp)
trap 'rm -f "$RESP_FILE"' EXIT
http_code=$(curl -sS -X POST "$ENDPOINT/api/v1/marketing-assets/upsert" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -o "$RESP_FILE" \
  -w "%{http_code}" \
  -d "$BODY") || die "curl failed"

case "$http_code" in
  200) log_ok "publish 200" ;;
  401) die "401 unauthorized — check publish.token" ;;
  400) die "400 invalid: $(cat $RESP_FILE)" ;;
  409) log_warn "409 duplicate active — likely raced; safe to retry" ;;
  *)   die "unexpected $http_code: $(cat $RESP_FILE)" ;;
esac
