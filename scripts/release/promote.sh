#!/usr/bin/env bash
# Usage: promote.sh <version>
# Promotes a beta release to the stable channel on the nusto-remote server.
# 409 (stable already has this version) is treated as idempotent success.

source "$(dirname "$0")/lib/log.sh"

VERSION="${1:?usage: promote.sh <version>}"
cd "$(repo_root)"

ENDPOINT=$(read_cred .publish.endpoint)
TOKEN=$(read_cred .publish.token)

BODY=$(jq -n \
  --arg v "$VERSION" \
  '{platform:"macos", arch:"universal",
    from_channel:"beta", to_channel:"stable", version:$v}')

log_info "POST $ENDPOINT/api/v1/releases/promote (beta→stable version=$VERSION)"

RESP_FILE=$(mktemp)
trap 'rm -f "$RESP_FILE"' EXIT

http_code=$(curl -sS -X POST "$ENDPOINT/api/v1/releases/promote" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -o "$RESP_FILE" \
  -w "%{http_code}" \
  -d "$BODY") || die "curl failed (network unreachable?)"

case "$http_code" in
  200)
    log_ok "promoted $VERSION beta→stable"
    ;;
  409)
    log_warn "409 — stable already has $VERSION"
    log_ok "treating as idempotent success"
    ;;
  404)
    cat "$RESP_FILE" >&2
    die "404 — no beta release found for version $VERSION"
    ;;
  401)
    cat "$RESP_FILE" >&2
    die "401 — check publish.token in .release/credentials.json"
    ;;
  400)
    cat "$RESP_FILE" >&2
    die "400 — server rejected body (see above)"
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
