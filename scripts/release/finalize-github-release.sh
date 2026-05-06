#!/usr/bin/env bash
# Usage: finalize-github-release.sh <version>
#
# Publishes the draft GitHub Release after publish.sh has successfully updated
# nusto-remote. Keep this as the final public step so the app updater never
# points at an asset that has not been registered server-side.

source "$(dirname "$0")/lib/log.sh"

VERSION="${1:?usage: finalize-github-release.sh <version>}"
TAG="v${VERSION}"

cd "$(repo_root)"
REPO="$(github_repo)"

command -v gh >/dev/null || die "GitHub CLI not found (brew install gh)"
gh auth status -h github.com >/dev/null 2>&1 || die "gh is not authenticated (run 'gh auth login')"
gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1 \
  || die "GitHub Release $REPO@$TAG does not exist"

log_info "publishing GitHub Release $REPO@$TAG"
gh release edit "$TAG" --repo "$REPO" --draft=false --latest >/dev/null \
  || die "gh release edit failed"

log_ok "published GitHub Release $REPO@$TAG"
