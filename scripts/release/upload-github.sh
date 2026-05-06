#!/usr/bin/env bash
# Usage: upload-github.sh <version> [--with-dmg]
#
# Uploads dist/release/<v>/Nusto-<v>-<ts>.{zip,dmg} plus sha256.txt to a
# draft GitHub Release. Writes dist/release/<v>/upload-result.json with the
# browser download URLs consumed by publish.sh.

source "$(dirname "$0")/lib/log.sh"

VERSION="${1:?usage: upload-github.sh <version> [--with-dmg]}"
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
NOTES_FILE="${DIR}/notes.md"
SHA_FILE="${DIR}/sha256.txt"
TAG="v${VERSION}"
REPO="$(github_repo)"

command -v gh >/dev/null || die "GitHub CLI not found (brew install gh)"
gh auth status -h github.com >/dev/null 2>&1 || die "gh is not authenticated (run 'gh auth login')"
[[ -d "$DIR" ]] || die "$DIR missing - run package.sh first"
[[ -f "$NOTES_FILE" ]] || die "$NOTES_FILE missing - generate release notes first"
[[ -f "$SHA_FILE" ]] || die "$SHA_FILE missing - run package.sh first"

find_one() {
  local suffix="$1"
  local matches=()
  while IFS= read -r f; do
    [[ -n "$f" ]] && matches+=("$f")
  done < <(ls "${DIR}/Nusto-${VERSION}-"*"$suffix" 2>/dev/null | grep -v notarize || true)

  if (( ${#matches[@]} == 0 )); then
    return 1
  fi
  if (( ${#matches[@]} > 1 )); then
    die "multiple $suffix files found in $DIR; clean up before rerun"
  fi
  printf "%s" "${matches[0]}"
}

sha_for() {
  local name="$1"
  awk -v wanted="$name" '$2 == wanted { print $1 }' "$SHA_FILE"
}

file_size() {
  stat -f%z "$1"
}

ZIP_PATH="$(find_one .zip)" || die "no Nusto-${VERSION}-*.zip found in $DIR - run package.sh"
ZIP_NAME="$(basename "$ZIP_PATH")"
ZIP_SHA="$(sha_for "$ZIP_NAME")"
[[ "$ZIP_SHA" =~ ^[0-9a-f]{64}$ ]] || die "sha256.txt missing sha for $ZIP_NAME"

DMG_PATH=""
DMG_NAME=""
DMG_SHA=""
if (( WITH_DMG )); then
  DMG_PATH="$(find_one .dmg)" || die "--with-dmg but no Nusto-${VERSION}-*.dmg found in $DIR"
  DMG_NAME="$(basename "$DMG_PATH")"
  DMG_SHA="$(sha_for "$DMG_NAME")"
  [[ "$DMG_SHA" =~ ^[0-9a-f]{64}$ ]] || die "sha256.txt missing sha for $DMG_NAME"
fi

git rev-parse -q --verify "refs/tags/$TAG" >/dev/null \
  || die "local tag $TAG missing - commit the version bump and create the tag before uploading"

if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  log_info "draft release $TAG already exists on $REPO"
else
  log_info "creating draft GitHub Release $REPO@$TAG"
  gh release create "$TAG" \
    --repo "$REPO" \
    --draft \
    --verify-tag \
    --title "Nusto ${TAG}" \
    --notes-file "$NOTES_FILE" \
    >/dev/null \
    || die "gh release create failed"
fi

upload_asset() {
  local path="$1"
  local name
  local local_size
  local remote_size
  name="$(basename "$path")"
  local_size="$(file_size "$path")"
  remote_size="$(gh release view "$TAG" --repo "$REPO" --json assets -q ".assets[] | select(.name == \"$name\") | .size" 2>/dev/null || true)"

  if [[ -n "$remote_size" ]]; then
    [[ "$remote_size" == "$local_size" ]] \
      || die "asset $name already exists on GitHub with size $remote_size, local size is $local_size"
    log_info "asset already uploaded, skipping: $name"
    return
  fi

  log_info "uploading $name to $REPO@$TAG"
  gh release upload "$TAG" "$path" --repo "$REPO" >/dev/null \
    || die "gh release upload failed for $name"
}

upload_asset "$ZIP_PATH"
if (( WITH_DMG )); then
  upload_asset "$DMG_PATH"
fi
upload_asset "$SHA_FILE"

RELEASE_URL="$(gh release view "$TAG" --repo "$REPO" --json url -q .url)"
ZIP_URL="https://github.com/${REPO}/releases/download/${TAG}/${ZIP_NAME}"
DMG_URL=""
if (( WITH_DMG )); then
  DMG_URL="https://github.com/${REPO}/releases/download/${TAG}/${DMG_NAME}"
fi

RESULT_PATH="${DIR}/upload-result.json"
RESULT_TMP="$(mktemp)"
jq -n \
  --arg version "$VERSION" \
  --arg repo "$REPO" \
  --arg tag "$TAG" \
  --arg uploadedAt "$(date -u "+%Y-%m-%dT%H:%M:%SZ")" \
  --arg releaseUrl "$RELEASE_URL" \
  --arg zipName "$ZIP_NAME" \
  --arg zipUrl "$ZIP_URL" \
  --arg zipSha "$ZIP_SHA" \
  --argjson zipSize "$(file_size "$ZIP_PATH")" \
  --arg dmgName "$DMG_NAME" \
  --arg dmgUrl "$DMG_URL" \
  --arg dmgSha "$DMG_SHA" \
  --argjson dmgSize "$([[ -n "$DMG_PATH" ]] && file_size "$DMG_PATH" || printf 0)" \
  '{
    version: $version,
    uploadedAt: $uploadedAt,
    provider: "github-releases",
    repo: $repo,
    tag: $tag,
    releaseUrl: $releaseUrl,
    zip: {
      filename: $zipName,
      url: $zipUrl,
      sha256: $zipSha,
      size: $zipSize
    },
    dmg: (
      if $dmgName == "" then null
      else {
        filename: $dmgName,
        url: $dmgUrl,
        sha256: $dmgSha,
        size: $dmgSize
      }
      end
    )
  }' > "$RESULT_TMP"
mv "$RESULT_TMP" "$RESULT_PATH"

log_ok "wrote $RESULT_PATH"
log_ok "GitHub draft release: $RELEASE_URL"
