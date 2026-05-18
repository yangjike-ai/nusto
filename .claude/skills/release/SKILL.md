---
name: release
description: Run the full macOS packaging + publishing pipeline. Use when the user says "/release", "发版", "打包发布", "出 dmg", or otherwise asks to ship a new build of the nusto Mac app.
---

# Release Skill

End-to-end ship a new version of the nusto macOS app: bump version → build → notarize → package → upload → publish → tag.

The orchestration lives here. **Do not re-implement** any phase inline. Each phase is a script under `scripts/release/`. Your job is:

1. Run the script.
2. Surface its output to the user.
3. On success, advance.
4. On failure, surface the error + suggested next step, and abort.

## Architecture invariants

- **Idempotent.** Failed runs leave state that subsequent runs detect and resume from.
- **Master stays clean.** Version bump is uncommitted until phase 9. Tag and bump commit land together.
- **One up-front confirmation.** After preflight + bump --dry-run + notes, present everything to the user once. They reply once. After that, no per-phase prompts unless something fails.
- **Scripts write; orchestrator reads.** You never modify `.release/credentials.json`, `.release/state.json`, `dist/`, or push tags directly. Scripts do the work.

## Process

### Phase 0 — Preflight

Run:

```bash
./scripts/release/preflight.sh
```

If it exits non-zero, read its output, fix the issue (or instruct the user to), abort. Do not auto-retry.

### Phase 1 — Bump (dry-run)

Run:

```bash
./scripts/release/bump-version.sh --dry-run
```

Capture stdout: it is `<next-version> <next-build>` (space-separated). Stderr shows current/next.

### Phase 2 — Notes (draft)

Run (using the version from phase 1):

```bash
./scripts/release/notes.sh <next-version> > /tmp/release-notes-draft.md
```

Print the contents of `/tmp/release-notes-draft.md` to the user.

### Phase 3 — Begin confirmation (the only big confirmation)

Show the user:

```
About to release:
  Bumping  <current-version> (<current-build>) → <next-version> (<next-build>)
  Channel  stable
  Notes:
    <first 5 lines of /tmp/release-notes-draft.md>
    ...
  Upload   zip only  /  zip + dmg

Reply: y to proceed, n to abort, "edit notes" to revise, "with dmg" to enable dmg, "minor"/"major" to change bump kind.
```

Wait for the user reply. Only the literal `y` proceeds. Anything else is interpreted:
- `n` → abort with no side effects
- `edit notes` → ask user for the new content, write to `/tmp/release-notes-draft.md`, re-show the confirmation
- `with dmg` → set `WITH_DMG=1`, re-show the confirmation
- `minor` / `major` → re-run phase 1 dry-run with the new flag, re-show confirmation
- explicit version like `1.2.0 5` → call `./scripts/release/bump-version.sh --dry-run 1.2.0 5`, re-show

### Phase 4 — Bump (real)

Run (no `--dry-run`):

```bash
./scripts/release/bump-version.sh [<args from confirmation>]
```

This writes `project.yml` + regenerates `nusto.xcodeproj/project.pbxproj`. Working tree is now dirty.

### Phase 5 — Build

Run:

```bash
./scripts/release/build.sh <next-version>
```

This blocks for 2–30 minutes during notarization. Stream output to user. Exit code 2 = notarization Invalid; surface log path + abort.

The script's notary submit helper tries `--s3-acceleration` first and falls
back to `--no-s3-acceleration` if the upload path fails. Treat `Invalid` as an
Apple validation failure, but treat upload errors like
`abortedUpload`, `HTTPClientError.deadlineExceeded`, or
`Network.NWError error 54 - Connection reset by peer` as network routing
failures. Do not wait indefinitely on old `In Progress` submissions created by
an aborted upload; retry through the script so the alternate S3 path is tried.

### Phase 6 — Package

Move the notes from /tmp into the version dir:

```bash
mkdir -p dist/release/<next-version>
cp /tmp/release-notes-draft.md dist/release/<next-version>/notes.md
```

Then:

```bash
./scripts/release/package.sh <next-version> [--with-dmg]
```

If DMG notarization fails with an upload/network error, check the latest
submissions before deciding what to do:

```bash
xcrun notarytool history --keychain-profile nusto-notary --output-format json | jq '.history[:5]'
```

- Latest matching DMG is `Accepted`: staple it, then rerun package:
  `xcrun stapler staple dist/release/<next-version>/Nusto-<next-version>-<ts>.dmg`
  and `./scripts/release/package.sh <next-version>`.
- Latest matching DMG is only `In Progress` after an aborted upload: do not
  block the release by waiting on it forever. Rerun `package.sh`; the script
  retries with the alternate S3 mode.
- `Invalid`: fetch and surface the notary log, then abort.

### Phase 7 — Upload

Run:

```bash
./scripts/release/upload.mjs <next-version> [--with-dmg]
```

### Phase 8 — Publish

Run:

```bash
./scripts/release/publish.sh <next-version>
```

### Phase 9 — Finalize (commit + tag + push)

Run inline:

```bash
git add project.yml nusto.xcodeproj/project.pbxproj
git commit -m "release: v<next-version> (build <next-build>)" -m "$(cat dist/release/<next-version>/notes.md)"
git tag -a v<next-version> -m "Release v<next-version>"
git push --atomic origin master v<next-version>
```

If `--atomic` rejects (`fatal: server does not support --atomic`), fall back to:

```bash
git push origin v<next-version>
git push origin master
```

Print `Released v<next-version>. CDN: <url-from-upload-result.json>. Server record: <id-from-publish-response>` and exit.

## Failure handling

Every script you run is `set -e` + idempotent. If a script exits non-zero:

1. Print the script's last 30 lines of stdout/stderr.
2. Suggest the next step (usually: fix the underlying issue, then re-run `/release`).
3. **Do not auto-retry.** Phase 0 will detect partial state on the next run and resume from where it stopped.

## What you must NOT do

- Do not skip phase 0 failures. Fix them.
- Do not call any write operation before phase 4. (No `xcodegen generate`, no `git add`, no upload, no publish.)
- Do not modify `.release/credentials.json`, `.release/state.json`, `dist/release/.../upload-result.json` by hand. Scripts own these.
- Do not push the tag without a successful publish (phase 8 must return success).
- Do not retry notarization Invalid. Surface the log path; the user must inspect.
- Do not bypass the `https://` check in `project.yml` `preBuildScripts` by editing `project.yml` to relax it. Use ngrok or a deployed https URL.

## Reference docs

- Spec: `docs/superpowers/specs/2026-05-05-release-skill-design.md`
- Setup (one-time prereq): `docs/release-setup.md`
- Implementation plan: `docs/superpowers/plans/2026-05-05-release-skill.md`
