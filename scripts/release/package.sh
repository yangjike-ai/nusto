#!/usr/bin/env bash
# Usage: package.sh <version> [--with-dmg]
# Produces:
#   dist/release/<v>/Nusto-<v>-<ts>.zip
#   dist/release/<v>/Nusto-<v>-<ts>.dmg     (only with --with-dmg)
#   dist/release/<v>/sha256.txt
#
# Idempotent: if a Nusto-<v>-*.zip already exists, reuses that timestamp
# (same for dmg). Multiple matches abort.
#
# Cleanup: deletes intermediate notarize.zip (no longer needed after staple).

source "$(dirname "$0")/lib/log.sh"

VERSION="${1:?usage: package.sh <version> [--with-dmg]}"
WITH_DMG=0
shift
while [[ $# -gt 0 ]]; do
  case "$1" in
    --with-dmg) WITH_DMG=1; shift ;;
    *) die "unknown arg: $1" ;;
  esac
done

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

# Final zip
if [[ -f "$ZIP_PATH" ]]; then
  log_info "[zip] already exists: $ZIP_PATH"
else
  log_info "[zip] creating $ZIP_PATH"
  ditto -c -k --keepParent "$APP" "$ZIP_PATH" || die "ditto failed"
fi

# DMG (optional)
if (( WITH_DMG )); then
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
fi

# sha256.txt — generate fresh each run
log_info "computing sha256"
SHA_FILE="${DIR}/sha256.txt"
zip_basename="$(basename "$ZIP_PATH")"
if (( WITH_DMG )); then
  dmg_basename="$(basename "$DMG_PATH")"
  (cd "$DIR" && shasum -a 256 "$zip_basename" "$dmg_basename" > sha256.txt)
else
  (cd "$DIR" && shasum -a 256 "$zip_basename" > sha256.txt)
fi

# Cleanup intermediate notarize.zip
if [[ -f "${DIR}/notarize.zip" ]]; then
  log_info "removing intermediate notarize.zip"
  rm -f "${DIR}/notarize.zip"
fi

log_ok "packaged $VERSION:"
log_ok "  zip:    $ZIP_PATH"
(( WITH_DMG )) && log_ok "  dmg:    $DMG_PATH"
log_ok "  sha256: $SHA_FILE"
cat "$SHA_FILE" >&2
