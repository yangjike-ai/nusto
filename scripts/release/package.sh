#!/usr/bin/env bash
# Usage: package.sh <version>
# Produces (always):
#   dist/release/<v>/Nusto-<v>-<ts>.zip       (for OTA self-update)
#   dist/release/<v>/Nusto-<v>-<ts>.dmg       (notarized + stapled, for web download)
#   dist/release/<v>/sha256.txt
#
# Idempotent: if Nusto-<v>-*.zip already exists the timestamp is reused; the
# zip / dmg / dmg-notary steps each check their outputs before rerunning.
#
# Cleanup: deletes intermediate notarize.zip after the .app is stapled (left
# by build.sh).

source "$(dirname "$0")/lib/log.sh"

VERSION="${1:?usage: package.sh <version>}"
cd "$(repo_root)"

DIR="dist/release/${VERSION}"
APP="${DIR}/Nusto.app"

[[ -d "$APP" ]] || die "$APP missing — run build.sh first"

# Decide timestamp — reuse existing or create new
existing_zips=()
while IFS= read -r f; do
  [[ -n "$f" ]] && existing_zips+=("$f")
done < <(ls "${DIR}/Nusto-${VERSION}-"*.zip 2>/dev/null | grep -v notarize.zip || true)

if (( ${#existing_zips[@]} > 1 )); then
  die "multiple existing zip files in $DIR; clean up before rerun"
elif (( ${#existing_zips[@]} == 1 )); then
  ZIP_PATH="${existing_zips[0]}"
  TS=$(basename "$ZIP_PATH" | sed -E "s/^Nusto-${VERSION}-(.*)\.zip$/\1/")
  log_info "reusing existing timestamp: $TS"
else
  TS=$(TZ=Asia/Shanghai date +%Y%m%d-%H%M)
  ZIP_PATH="${DIR}/Nusto-${VERSION}-${TS}.zip"
  log_info "new timestamp: $TS"
fi

DMG_PATH="${DIR}/Nusto-${VERSION}-${TS}.dmg"

# 1. Final zip (from already-stapled .app)
if [[ -f "$ZIP_PATH" ]]; then
  log_info "[zip] already exists: $ZIP_PATH"
else
  log_info "[zip] creating $ZIP_PATH"
  ditto -c -k --keepParent "$APP" "$ZIP_PATH" || die "ditto failed"
fi

# 2. DMG (created from already-stapled .app)
if [[ -f "$DMG_PATH" ]]; then
  log_info "[dmg] already exists: $DMG_PATH"
else
  log_info "[dmg] creating $DMG_PATH"
  STAGING=$(mktemp -d)
  trap 'rm -rf "$STAGING"' EXIT
  cp -R "$APP" "$STAGING/"
  ln -s /Applications "$STAGING/Applications"
  hdiutil create \
    -volname "Nusto $VERSION" \
    -srcfolder "$STAGING" \
    -ov \
    -format UDZO \
    "$DMG_PATH" \
    || die "hdiutil failed"
  trap - EXIT
  rm -rf "$STAGING"
fi

# 3. Code-sign the DMG container (required for Gatekeeper after web download).
#    Without this, spctl rejects with "no usable signature" — notarization alone
#    does not pass Gatekeeper on stapled-but-unsigned dmgs.
if codesign --verify --verbose "$DMG_PATH" >/dev/null 2>&1; then
  log_info "[dmg-sign] already signed: $DMG_PATH"
else
  log_info "[dmg-sign] code-signing $DMG_PATH"
  codesign --sign "Developer ID Application" \
    --timestamp \
    "$DMG_PATH" \
    || die "codesign (dmg) failed"
fi

# 4. Notarize + staple the DMG itself (idempotent: skip if already stapled)
if xcrun stapler validate "$DMG_PATH" >/dev/null 2>&1; then
  log_info "[dmg-notary] already stapled: $DMG_PATH"
else
  log_info "[dmg-notary] submitting $DMG_PATH (this takes 2–30 minutes)"
  DMG_NOTARY_OUT="${DIR}/dmg-notary-submit.json"
  if xcrun notarytool submit "$DMG_PATH" \
       --keychain-profile "nusto-notary" \
       --wait \
       --output-format json \
       > "$DMG_NOTARY_OUT"; then
    status=$(jq -r '.status' "$DMG_NOTARY_OUT")
    sub_id=$(jq -r '.id' "$DMG_NOTARY_OUT")
    log_info "[dmg-notary] submission $sub_id → status: $status"
    if [[ "$status" == "Accepted" ]]; then
      log_info "[dmg-notary] stapling ticket onto dmg"
      xcrun stapler staple "$DMG_PATH" || die "stapler staple (dmg) failed"
    elif [[ "$status" == "Invalid" ]]; then
      log_error "[dmg-notary] Invalid for submission $sub_id; fetching log"
      xcrun notarytool log "$sub_id" --keychain-profile "nusto-notary" \
        > "${DIR}/dmg-notarize.log" 2>/dev/null || true
      log_error "see ${DIR}/dmg-notarize.log for details (first 30 lines below)"
      head -30 "${DIR}/dmg-notarize.log" >&2 || true
      exit 2
    else
      die "[dmg-notary] unexpected status: $status"
    fi
  else
    die "[dmg-notary] notarytool submit failed (check network + nusto-notary profile)"
  fi
fi

# 5. sha256.txt — generated AFTER staple, since stapling rewrites the dmg.
log_info "computing sha256"
SHA_FILE="${DIR}/sha256.txt"
zip_basename="$(basename "$ZIP_PATH")"
dmg_basename="$(basename "$DMG_PATH")"
(cd "$DIR" && shasum -a 256 "$zip_basename" "$dmg_basename" > sha256.txt)

# 6. Cleanup intermediate notarize.zip (the .app-side notary artifact)
if [[ -f "${DIR}/notarize.zip" ]]; then
  log_info "removing intermediate notarize.zip"
  rm -f "${DIR}/notarize.zip"
fi

log_ok "packaged $VERSION:"
log_ok "  zip:    $ZIP_PATH"
log_ok "  dmg:    $DMG_PATH (stapled)"
log_ok "  sha256: $SHA_FILE"
cat "$SHA_FILE" >&2
