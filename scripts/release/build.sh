#!/usr/bin/env bash
# Usage: build.sh <version>
# Runs the 6-step build pipeline: archive → export → notarize-zip → notarize-submit
# → staple → verify. Each step is idempotent — outputs are checked before re-running.
#
# Exit codes:
#   0   success (the .app at dist/release/<v>/Nusto.app is stapled + Gatekeeper-accepted)
#   1   non-recoverable error
#   2   notarize Invalid (notarize.log written for inspection)

source "$(dirname "$0")/lib/log.sh"

VERSION="${1:?usage: build.sh <version>}"
cd "$(repo_root)"

ARCHIVE="dist/build/${VERSION}.xcarchive"
EXPORT_DIR="dist/release/${VERSION}"
APP="${EXPORT_DIR}/Nusto.app"
NOTARIZE_ZIP="${EXPORT_DIR}/notarize.zip"
NOTARIZED_MARKER="${EXPORT_DIR}/.notarized"

# NUSTO_SERVER_BASE_URL is required by project.yml's preBuildScripts for Release.
# Read from credentials.json publish.endpoint (single source of truth).
SERVER_URL=$(read_cred .publish.endpoint)
TEAM_ID=$(read_cred .apple.teamId)
EXPORT_OPTIONS="${EXPORT_DIR}/ExportOptions.plist"

mkdir -p "dist/build" "$EXPORT_DIR"

cat > "$EXPORT_OPTIONS" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>developer-id</string>
  <key>teamID</key>
  <string>${TEAM_ID}</string>
  <key>signingStyle</key>
  <string>manual</string>
  <key>destination</key>
  <string>export</string>
</dict>
</plist>
EOF

# 3.1 archive
if [[ -f "${ARCHIVE}/Info.plist" ]]; then
  log_info "[3.1] archive already exists, skipping"
else
  log_info "[3.1] archiving (NUSTO_SERVER_BASE_URL=$SERVER_URL)"
  NUSTO_SERVER_BASE_URL="$SERVER_URL" \
    xcodebuild -scheme nusto \
               -configuration Release \
               -archivePath "$ARCHIVE" \
               DEVELOPMENT_TEAM="$TEAM_ID" \
               archive \
    || die "archive failed"
fi

# 3.2 export
if [[ -d "$APP" ]]; then
  log_info "[3.2] export already exists, skipping"
else
  log_info "[3.2] exporting Developer ID .app"
  xcodebuild -exportArchive \
    -archivePath "$ARCHIVE" \
    -exportOptionsPlist "$EXPORT_OPTIONS" \
    -exportPath "$EXPORT_DIR" \
    || die "export failed"
fi

# 3.2b nested executable signing
# SwiftPM builds the bundled MCP bridge separately, then the app build copies it
# into Contents/Resources. Apple notarization requires nested executables to
# carry hardened runtime too, not only the outer app bundle.
NESTED_MCP="${APP}/Contents/Resources/nusto-mcp"
if [[ -f "$NESTED_MCP" ]]; then
  mcp_sig=$(codesign -dv --verbose=4 "$NESTED_MCP" 2>&1 || true)
  if ! grep -Eq 'CodeDirectory .* flags=.*\(runtime\)' <<<"$mcp_sig"; then
    log_info "[3.2b] signing nusto-mcp with hardened runtime"
    codesign --force \
      --sign "Developer ID Application" \
      --options runtime \
      --timestamp \
      "$NESTED_MCP" \
      || die "codesign nusto-mcp failed"

    log_info "[3.2b] resealing .app after nested executable signing"
    codesign --force \
      --sign "Developer ID Application" \
      --options runtime \
      --timestamp \
      "$APP" \
      || die "codesign app after nusto-mcp signing failed"

    # Existing notarization artifacts were produced from the pre-fix bundle.
    rm -f "$NOTARIZE_ZIP" "$NOTARIZED_MARKER" \
      "${EXPORT_DIR}/notary-submit.json" "${EXPORT_DIR}/notarize.log"
  else
    log_info "[3.2b] nusto-mcp already has hardened runtime"
  fi

  mcp_sig=$(codesign -dv --verbose=4 "$NESTED_MCP" 2>&1 || true)
  grep -Eq 'CodeDirectory .* flags=.*\(runtime\)' <<<"$mcp_sig" \
    || die "nusto-mcp is still missing hardened runtime"
  codesign --verify --deep --strict --verbose=2 "$APP" \
    || die "codesign verify failed after nusto-mcp signing"
fi

# 3.3 notarize.zip
if [[ -f "$NOTARIZE_ZIP" ]]; then
  log_info "[3.3] notarize.zip already exists, skipping"
else
  log_info "[3.3] creating notarize.zip with ditto"
  ditto -c -k --keepParent "$APP" "$NOTARIZE_ZIP" || die "ditto failed"
fi

# 3.4 notarize submit + wait
if [[ -f "$NOTARIZED_MARKER" ]]; then
  log_info "[3.4] already notarized, skipping"
else
  log_info "[3.4] submitting to Apple notary (this takes 2–30 minutes; --wait blocks)"
  NOTARY_OUT="${EXPORT_DIR}/notary-submit.json"
  if notary_submit_wait "$NOTARIZE_ZIP" "$NOTARY_OUT" "app-notary"; then
    status=$(jq -r '.status' "$NOTARY_OUT")
    sub_id=$(jq -r '.id' "$NOTARY_OUT")
    log_info "submission $sub_id → status: $status"
    if [[ "$status" == "Accepted" ]]; then
      touch "$NOTARIZED_MARKER"
    elif [[ "$status" == "Invalid" ]]; then
      log_error "notarize Invalid for submission $sub_id; fetching log"
      xcrun notarytool log "$sub_id" --keychain-profile "nusto-notary" \
        > "${EXPORT_DIR}/notarize.log" 2>/dev/null || true
      log_error "see ${EXPORT_DIR}/notarize.log for details (first 30 lines below)"
      head -30 "${EXPORT_DIR}/notarize.log" >&2 || true
      exit 2
    else
      die "unexpected notarize status: $status"
    fi
  else
    die "notarytool submit failed (check network + nusto-notary profile)"
  fi
fi

# 3.5 staple
if xcrun stapler validate "$APP" >/dev/null 2>&1; then
  log_info "[3.5] already stapled, skipping"
else
  log_info "[3.5] stapling notarization ticket onto .app"
  xcrun stapler staple "$APP" || die "stapler staple failed"
fi

# 3.6 verify
log_info "[3.6] verifying staple + Gatekeeper"
xcrun stapler validate "$APP" || die "stapler validate failed"
spctl --assess --type execute -vv "$APP" 2>&1 | grep -q "accepted" \
  || die "spctl rejected the bundle"

# Verify version in Info.plist matches expected
got_ver=$(plutil -p "${APP}/Contents/Info.plist" | grep CFBundleShortVersionString | sed -E 's/.*=> "([^"]+)"/\1/')
[[ "$got_ver" == "$VERSION" ]] || die "Info.plist CFBundleShortVersionString = $got_ver; expected $VERSION"

log_ok "build complete: $APP is stapled and Gatekeeper-accepted (v$VERSION)"
