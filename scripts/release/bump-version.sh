#!/usr/bin/env bash
# Usage:
#   bump-version.sh --dry-run                      # preview, no write
#   bump-version.sh                                # patch +1, build +1
#   bump-version.sh <semver> [<build>]             # explicit
#   bump-version.sh --minor                        # minor +1
#   bump-version.sh --major                        # major +1
#
# Reads/writes MARKETING_VERSION + CURRENT_PROJECT_VERSION in project.yml,
# regenerates nusto.xcodeproj/project.pbxproj via xcodegen.
# Does NOT perform git operations (commit/push happens in Phase 7).

source "$(dirname "$0")/lib/log.sh"

DRY_RUN=0
BUMP_KIND="patch"
EXPLICIT_VER=""
EXPLICIT_BUILD=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    --minor)   BUMP_KIND="minor"; shift ;;
    --major)   BUMP_KIND="major"; shift ;;
    -*)        die "unknown flag: $1" ;;
    *)
      if [[ -z "$EXPLICIT_VER" ]]; then
        EXPLICIT_VER="$1"; BUMP_KIND="explicit"
      elif [[ -z "$EXPLICIT_BUILD" ]]; then
        EXPLICIT_BUILD="$1"
      else
        die "too many positional args"
      fi
      shift
      ;;
  esac
done

cd "$(repo_root)"

current_ver=$(grep -E "^[[:space:]]+MARKETING_VERSION:" project.yml | head -1 | sed -E 's/.*MARKETING_VERSION:[[:space:]]*"?([^"]*)"?.*/\1/' | tr -d ' ')
current_build=$(grep -E "^[[:space:]]+CURRENT_PROJECT_VERSION:" project.yml | head -1 | sed -E 's/.*CURRENT_PROJECT_VERSION:[[:space:]]*"?([^"]*)"?.*/\1/' | tr -d ' ')

if [[ -z "$current_ver" || -z "$current_build" ]]; then
  log_warn "MARKETING_VERSION or CURRENT_PROJECT_VERSION absent in project.yml — first-run path"
  current_ver="0.0.0"
  current_build="0"
fi

case "$BUMP_KIND" in
  patch)
    IFS=. read -r M m p <<< "$current_ver"
    next_ver="$M.$m.$((p + 1))"
    next_build="$((current_build + 1))"
    ;;
  minor)
    IFS=. read -r M m _ <<< "$current_ver"
    next_ver="$M.$((m + 1)).0"
    next_build="$((current_build + 1))"
    ;;
  major)
    IFS=. read -r M _ _ <<< "$current_ver"
    next_ver="$((M + 1)).0.0"
    next_build="$((current_build + 1))"
    ;;
  explicit)
    [[ "$EXPLICIT_VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "explicit version must be MAJOR.MINOR.PATCH (got $EXPLICIT_VER)"
    next_ver="$EXPLICIT_VER"
    if [[ -n "$EXPLICIT_BUILD" ]]; then
      [[ "$EXPLICIT_BUILD" =~ ^[0-9]+$ ]] || die "build must be a non-negative integer (got $EXPLICIT_BUILD)"
      next_build="$EXPLICIT_BUILD"
    else
      next_build="$((current_build + 1))"
    fi
    ;;
esac

# First-run fallback: 0.0.0 patch-bump → propose 1.0.0(1) instead of 0.0.1
if [[ "$current_ver" == "0.0.0" && "$BUMP_KIND" == "patch" && "$next_ver" == "0.0.1" ]]; then
  next_ver="1.0.0"
  next_build="1"
fi

log_info "current: $current_ver ($current_build)"
log_info "next:    $next_ver ($next_build)"

if [[ "$DRY_RUN" == "1" ]]; then
  printf "%s %s\n" "$next_ver" "$next_build"
  exit 0
fi

# Write to project.yml — handle both present-line and absent-line cases
if grep -qE "^[[:space:]]+MARKETING_VERSION:" project.yml; then
  sed -i.bak -E "s|^([[:space:]]+)MARKETING_VERSION:[[:space:]]*\".*\"|\1MARKETING_VERSION: \"$next_ver\"|" project.yml
else
  # Insert before INFOPLIST_KEY_CFBundleDisplayName
  sed -i.bak -E "/^[[:space:]]+INFOPLIST_KEY_CFBundleDisplayName:/i\\
        MARKETING_VERSION: \"$next_ver\"
" project.yml
fi

if grep -qE "^[[:space:]]+CURRENT_PROJECT_VERSION:" project.yml; then
  sed -i.bak -E "s|^([[:space:]]+)CURRENT_PROJECT_VERSION:[[:space:]]*\".*\"|\1CURRENT_PROJECT_VERSION: \"$next_build\"|" project.yml
else
  sed -i.bak -E "/^[[:space:]]+MARKETING_VERSION:/a\\
        CURRENT_PROJECT_VERSION: \"$next_build\"
" project.yml
fi

rm -f project.yml.bak

log_info "regenerating pbxproj"
if [[ -x scripts/regenerate-xcodeproj.sh ]]; then
  scripts/regenerate-xcodeproj.sh >/dev/null
else
  xcodegen generate >/dev/null
fi

# Confirm pbxproj has the right values
got_ver=$(grep -m1 "MARKETING_VERSION" nusto.xcodeproj/project.pbxproj | sed -E 's/.*= ([^;]+);/\1/' | tr -d ' ')
got_build=$(grep -m1 "CURRENT_PROJECT_VERSION" nusto.xcodeproj/project.pbxproj | sed -E 's/.*= ([^;]+);/\1/' | tr -d ' ')

[[ "$got_ver" == "$next_ver" ]] || die "pbxproj MARKETING_VERSION mismatch: yml=$next_ver pbxproj=$got_ver"
[[ "$got_build" == "$next_build" ]] || die "pbxproj CURRENT_PROJECT_VERSION mismatch: yml=$next_build pbxproj=$got_build"

log_ok "bumped to $next_ver ($next_build); yml + pbxproj written (uncommitted)"
printf "%s %s\n" "$next_ver" "$next_build"
