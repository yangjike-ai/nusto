# GitHub Public Snapshot Sync

This runbook is the durable process for updating the public GitHub repository
from the private GitLab `master` branch.

Trigger phrase: when the user says "同步 GitHub 快照", use this document.

## Goal

Keep `https://github.com/yangjike-ai/nusto` updated with sanitized source code
while never exposing private GitLab history or local credentials.

The public repository uses its own history:

- Private source: `/Users/quying/work/gitlab/nusto`, branch `master`, remote `origin`.
- Public target: `https://github.com/yangjike-ai/nusto`, branch `main`, remote `github`.
- Snapshot worktree: `/Users/quying/.config/superpowers/worktrees/nusto/open-source-snapshot`.
- Snapshot branch: `codex/public-snapshot`, tracking `github/main`.

## Hard Rules

- Never run `git push --mirror` to GitHub.
- Never push `origin/master` directly to GitHub.
- Never include `.release/credentials.json`, `.release/state.json`, `.claude/`,
  `docs/superpowers/`, `dist/`, `scripts/release/node_modules/`,
  `GhosttyKit.xcframework/`, `.p8` files, or private release artifacts.
- Never preserve GitLab history on GitHub. Initial publication used a root
  commit; later syncs should add normal commits on top of GitHub `main`.
- Do destructive cleanup commands only inside the snapshot worktree, never
  inside `/Users/quying/work/gitlab/nusto`.
- Run the security checks below before every GitHub push and again against a
  fresh shallow clone after the push.

## Standard Sync

From the private source repo:

```sh
cd /Users/quying/work/gitlab/nusto
git status --short --branch
git fetch origin
git switch master
git pull --ff-only origin master
git fetch github main
```

If the user has uncommitted private work, ask whether to include it. By default,
sync only committed `master`.

Prepare the snapshot worktree:

```sh
SNAP=/Users/quying/.config/superpowers/worktrees/nusto/open-source-snapshot

if [ ! -d "$SNAP" ]; then
  git worktree add "$SNAP" -b codex/public-snapshot github/main
fi

cd "$SNAP"
git fetch github main
git switch codex/public-snapshot
git reset --hard github/main
git clean -fdx
```

Copy the current private tree into the snapshot worktree while excluding known
private/local artifacts:

```sh
SRC=/Users/quying/work/gitlab/nusto
SNAP=/Users/quying/.config/superpowers/worktrees/nusto/open-source-snapshot

find "$SNAP" -mindepth 1 ! -name .git -exec rm -rf {} +

rsync -a "$SRC"/ "$SNAP"/ \
  --exclude='.git' \
  --exclude='.claude/' \
  --exclude='.superpowers/' \
  --exclude='docs/superpowers/' \
  --exclude='.release/credentials.json' \
  --exclude='.release/state.json' \
  --exclude='dist/' \
  --exclude='scripts/release/node_modules/' \
  --exclude='GhosttyKit.xcframework/' \
  --exclude='default.profraw'
```

Restore or maintain the public-only overlay from GitHub `main`:

```sh
cd "$SNAP"
git checkout github/main -- \
  CONTRIBUTING.md \
  LICENSE \
  NOTICE \
  SECURITY.md \
  .release/credentials.example.json \
  docs/release-setup.md \
  scripts/release/upload-github.sh \
  scripts/release/finalize-github-release.sh \
  scripts/release/lib/log.sh \
  scripts/release/preflight.sh \
  scripts/release/build.sh \
  README.md \
  README.zh-CN.md
```

`AGENTS.md` is safe to publish and should normally come from the private
`master` copy. Do not restore it from `github/main` until it already exists
there.

Then remove internal-only release tooling that may have been copied from the
private tree:

```sh
rm -rf .claude docs/superpowers
rm -f scripts/release/.npmrc
rm -f scripts/release/package.json scripts/release/package-lock.json
rm -f scripts/release/upload.mjs scripts/release/ExportOptions.plist
```

Important: if private `README*`, `project.yml`, or `scripts/release/*` changed
meaningfully, reconcile those changes into the public overlay by hand. Keep the
public behavior:

- `GhosttyKit.xcframework` is built by `./scripts/setup.sh`, not committed.
- GitHub Releases stores assets; `nusto-remote` still controls update policy.
- Apple Team ID is not hard-coded in public source; release scripts read it from
  local `.release/credentials.json`.

Regenerate Xcode files if `project.yml` changed:

```sh
xcodegen generate
```

## Required Checks Before Push

Run from the snapshot worktree:

```sh
cd /Users/quying/.config/superpowers/worktrees/nusto/open-source-snapshot

git status --short --branch
git rev-list --parents -n 1 HEAD

git ls-files | rg -n '(^|/)(credentials\.json|state\.json|node_modules|dist|\.claude|docs/superpowers|AuthKey_|.*\.p8$|ExportOptions\.plist)$' || true

rg -n '(gitlab\.alibaba-inc|registry\.npm\.alibaba-inc|fl-file|@ali/toolbox|AuthKey_266JCM3Y9Z|HGJDNP72M7|3d2fbd7e-574e-4062-b253-d2f1d2d707c5|yangjike16@gmail\.com|Developer ID Application: xue)' -S --hidden --glob '!.git/**' --glob '!ghostty/**' || true

rg -n '(AKIA[0-9A-Z]{16}|-----BEGIN (RSA |OPENSSH |EC |DSA |PRIVATE )?KEY-----|xox[baprs]-[A-Za-z0-9-]+|ghp_[A-Za-z0-9_]{36,}|github_pat_[A-Za-z0-9_]+|sk-[A-Za-z0-9]{20,}|AIza[0-9A-Za-z_-]{35})' -S --hidden --glob '!.git/**' --glob '!ghostty/**' || true

bash -n scripts/release/*.sh scripts/release/lib/*.sh
git diff --check
xcodebuild -list -project nusto.xcodeproj
```

The two `rg ... || true` scans should print no sensitive matches. If they print
matches, inspect them before pushing.

## Commit And Push

Commit the sanitized snapshot:

```sh
SOURCE_SHA=$(cd /Users/quying/work/gitlab/nusto && git rev-parse --short HEAD)

git add -A
git commit -m "chore: sync public snapshot from internal master ${SOURCE_SHA}"
git push github codex/public-snapshot:main
```

Do not force-push unless the user explicitly asks. If a force push is ever
needed, use `--force-with-lease`, not plain `--force`.

## Verify Remote After Push

Verify the actual GitHub content, not just local files:

```sh
TMP=$(mktemp -d /tmp/nusto-github-verify.XXXXXX)
git clone --depth 1 https://github.com/yangjike-ai/nusto.git "$TMP"
cd "$TMP"

git rev-list --count HEAD
git log --oneline --decorate --max-count=3

git ls-files | rg -n '(^|/)(credentials\.json|state\.json|node_modules|dist|\.claude|docs/superpowers|AuthKey_|.*\.p8$|ExportOptions\.plist)$' || true

rg -n '(gitlab\.alibaba-inc|registry\.npm\.alibaba-inc|fl-file|@ali/toolbox|AuthKey_266JCM3Y9Z|HGJDNP72M7|3d2fbd7e-574e-4062-b253-d2f1d2d707c5|yangjike16@gmail\.com|Developer ID Application: xue)' -S --hidden --glob '!.git/**' --glob '!ghostty/**' || true

rg -n '(AKIA[0-9A-Z]{16}|-----BEGIN (RSA |OPENSSH |EC |DSA |PRIVATE )?KEY-----|xox[baprs]-[A-Za-z0-9-]+|ghp_[A-Za-z0-9_]{36,}|github_pat_[A-Za-z0-9_]+|sk-[A-Za-z0-9]{20,}|AIza[0-9A-Za-z_-]{35})' -S --hidden --glob '!.git/**' --glob '!ghostty/**' || true
```

Report the pushed commit, GitHub URL, and any remaining risks. If all scans are
empty, say that the fresh GitHub clone passed the configured sensitive-content
checks.
