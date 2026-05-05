# Release Skill — Design Spec

**Date:** 2026-05-05
**Scope:** End-to-end packaging + publishing pipeline for the macOS app, exposed as a `/release` slash command. Touches `nusto` (build/upload scripts, skill definition) and `nusto-remote` (publish endpoint).

## Background

Nusto already ships an in-app updater (`Sources/Update/UpdateController.swift`) that polls `POST /api/v1/releases/check` on the remote server and, on hit, downloads + sha256-verifies + installs a new build. What is missing is the **publishing side**: there is no automated way to go from "code on master is shippable" to "remote server has a new release record pointing at a notarized .zip on a public CDN". Today this would require manual Xcode Archive → Organizer Export → manual upload → manual API call, with no version-bump or git-tagging automation.

The user wants `/release` to be that one command. Goals: zero clicks in Xcode UI, no babysitting through long Apple notarization waits, idempotent so a failed step can be retried without re-doing the work that already succeeded.

## Goals

- One slash command (`/release`) drives version bump → build → notarize → package → upload → publish → tag, with a single up-front confirmation and minimal mid-flow prompts.
- All network/cryptographic operations are scripted (`xcodebuild`, `notarytool`, `stapler`, `ditto`, `hdiutil`, `@ali/toolbox`, `curl`) — no manual Xcode UI, no manual signing dialog.
- Each phase is independently re-runnable: a notarization failure does not invalidate a successful archive; an upload failure does not require re-archiving.
- The `master` branch never carries a "version-bumped but not actually shipped" commit. Bump + tag land together, only after the full pipeline succeeds.
- Sensitive credentials (toolbox accessToken, server publish token) live in a gitignored file; nothing leaks into the repo or commit history.
- The remote server gains an authenticated publish endpoint plus a "latest release" read endpoint, both protected by a server-side env var.

## Non-Goals

- **No GitHub Releases pipeline.** fl-file CDN URLs are externally accessible per the user; GitHub mirroring is deferred.
- **No DMG notarization.** The .app inside the DMG is notarized + stapled; Gatekeeper validates the .app on first launch. v1 does not separately notarize the DMG.
- **No fancy DMG.** No background image, no custom window layout — plain `hdiutil` UDZO with the .app and an `Applications` symlink.
- **No CI integration.** v1 is a local developer command. The shell scripts are CI-friendly but no CI workflow file is created.
- **No automatic rollback / revoke flow.** Bad releases get superseded by a new release with a higher version. The existing `revoke()` method on `ReleaseService` stays unused for now.
- **No multi-target publishing.** Single target (`nusto`), single platform (`macos`), single arch (`universal`). The data model already supports more, but the skill assumes the defaults.

## Decisions Reference

Locked in during brainstorm 2026-05-05:

| Item | Decision |
|---|---|
| Hash algorithm | sha256 (matches existing `Sources/Update/UpdateDownloadAndVerification.swift:54` and `releaseService.ts`) |
| Build path | B1 — fully scripted: `xcodebuild archive` → `notarytool submit --wait` → `xcodebuild -exportArchive` → `stapler staple` |
| CDN scope | fl-file via `@ali/toolbox`; URLs are externally accessible. No GitHub Releases for v1. |
| Release notes | Auto-generated from `git log <last-tag>..HEAD`, classified by conventional-commit type, user reviews/edits before publish |
| Version storage | `MARKETING_VERSION` + `CURRENT_PROJECT_VERSION` build settings in `project.yml`; xcodegen regenerates pbxproj |
| Default bump | patch +1 (`1.0.0 → 1.0.1`); build +1 every release |
| First-run version absence | Script writes `1.0.0 (1)` and asks user to confirm before saving |
| State cache priority | Server `/releases/latest` first → `.release/state.json` second → prompt user as last resort |
| Publish-endpoint auth | New env `NUSTO_RELEASE_PUBLISH_TOKEN`, bearer-token authenticated, `timingSafeEqual` compare |
| Confirmation granularity | One up-front "begin" confirmation; per-phase prompts only on failure |
| DMG notarization | No (only the .app inside is notarized + stapled) |
| Tag prefix | lowercase `v` (`v1.0.1`) |
| Phase order | Verified-then-commit: yml dirty during build, commit + tag only after publish succeeds |

## Phase Pipeline

Seven phases, executed in order. Phase 0 is a precondition check; phases 1–7 are work.

```
0. preflight     git/cert/notary/cred/disk/residual checks
1. bump          edit yml + xcodegen (uncommitted)
2. notes         git log → markdown, user edits
3. build         archive → notarize --wait → export → staple
4. package       zip + (optional dmg) + sha256.txt
5. upload        toolbox → CDN URLs in upload-result.json
6. publish       POST /api/v1/releases on nusto-remote
7. finalize      git commit (yml + pbxproj) + tag + atomic push
```

Phase 2 deliberately runs before phase 3 so the user reviews release notes while the (long) notarization step blocks in the background. Phases 1, 2, 3 all run after the up-front "begin" confirmation; the user is not prompted again unless something fails.

## File Layout

### `nusto` repo additions

```
.claude/skills/release/
  └─ SKILL.md                   # /release entry point — Claude follows this

scripts/release/
  ├─ preflight.sh               # phase 0
  ├─ bump-version.sh            # phase 1 (no git ops)
  ├─ notes.sh                   # phase 2 (git log → markdown to stdout)
  ├─ build.sh                   # phase 3 full pipeline (archive/notarize/export/staple)
  ├─ package.sh                 # phase 4 (zip + optional dmg + sha256)
  ├─ upload.mjs                 # phase 5 (Node ESM, depends on @ali/toolbox)
  ├─ publish.sh                 # phase 6 (curl + jq)
  ├─ ExportOptions.plist        # static, used by phase 3 export
  ├─ package.json               # npm sub-project for upload.mjs
  ├─ .npmrc                     # @ali registry
  └─ lib/                       # shared bash helpers (logging, retries, json read)

.release/                       # gitignored (credentials.example.json committed)
  ├─ credentials.json           # toolbox + publish creds
  ├─ credentials.example.json   # template (committed)
  └─ state.json                 # last-published metadata cache

dist/                           # gitignored
  ├─ build/                     # xcarchive intermediate
  └─ release/{version}/         # final products (.app, .zip, .dmg, sha256.txt, notes.md, upload-result.json)
```

### `.gitignore` additions

```
.release/credentials.json
.release/state.json
dist/
scripts/release/node_modules/
```

`.release/credentials.example.json` and the rest of `scripts/release/` are committed.

### `project.yml` changes

Add to `targets.nusto.settings.base`:

```yaml
MARKETING_VERSION: "1.0.0"
CURRENT_PROJECT_VERSION: "1"
```

(Existing signing config — `CODE_SIGN_STYLE: Manual`, `CODE_SIGN_IDENTITY: "Developer ID Application"`, `DEVELOPMENT_TEAM: "HGJDNP72M7"` — already in place from the prerequisite setup.)

### `nusto-remote` changes

```
src/server/config.ts          # +NUSTO_RELEASE_PUBLISH_TOKEN
src/server/http/auth.ts       # +requireReleasePublisher helper
src/server/http/routes.ts     # +POST /api/v1/releases, +GET /api/v1/releases/latest
src/server/services/releaseService.ts        # +findLatest method
src/server/db/repositories.ts # +findLatest in PostgresReleaseRepository + InMemoryReleaseRepository
src/server/http/errors.ts     # +RELEASE_PUBLISH_DISABLED, _UNAUTHORIZED, _INVALID, _DUPLICATE
src/shared/protocol.ts        # +ReleasePublishRequestSchema, ReleaseLatestQuerySchema (zod)
```

## Phase Specifications

### Phase 0 — Preflight (`preflight.sh`)

Synchronous checks, abort on first failure with a remediation pointer. Soft-warn (do not abort) for items marked ⚠.

| # | Check | On failure |
|---|---|---|
| 1 | PWD is repo root (`project.yml` + `nusto.xcodeproj/` exist) | abort: cd to repo root |
| 2 | Current branch is `master` | abort: switch branch |
| 3 | Working tree is clean OR only `project.yml` + `nusto.xcodeproj/project.pbxproj` modified (residual from prior bump) | residual-only → prompt resume/discard; other dirty → abort |
| 4 | `git fetch origin` succeeds + local `master` not behind `origin/master` | abort: pull --rebase |
| 5 | `xcodegen` on PATH | abort: `brew install xcodegen` |
| 6 | `Developer ID Application` cert in login keychain | abort, link to `docs/release-setup.md` Step 2 |
| 7 | `nusto-notary` keychain profile exists | abort, link to Step 4 |
| 8 | `.release/credentials.json` exists with required fields | missing file → write template from example, abort with "fill publish.token"; missing fields → abort listing missing keys |
| 9 | `scripts/release/node_modules/` exists | absent → run `npm install`, do not abort |
| 10 | Free space on volume holding `dist/` ≥ 1 GB | abort: free disk |
| 11 | ⚠ Server reachable: `GET ${endpoint}/api/v1/releases/latest?platform=macos&arch=universal&channel=stable` (3s timeout) | unreachable → warn only; phase 6 fallback handles this |
| 12 | ⚠ Residual artifacts in `dist/` matching the version about to be bumped | found → prompt reuse/delete/abort |

### Phase 1 — Version Bump (`bump-version.sh`)

Signature: `bump-version.sh [--dry-run] [<semver> [<build>]]`

Behavior:

```
1. Read MARKETING_VERSION + CURRENT_PROJECT_VERSION from project.yml.
   If either is missing, treat as uninitialized: propose 1.0.0 (1).
2. Compute next:
   - default: semver patch +1, build +1
   - --minor / --major: bump those instead of patch
   - explicit args: <semver> <build> override default
3. If --dry-run: print "current → next" and exit 0 without writing.
4. Otherwise: edit project.yml (yq or sed), run `xcodegen generate`,
   re-grep pbxproj to confirm the values landed.
```

No git operations. Both `project.yml` and `nusto.xcodeproj/project.pbxproj` are left dirty in the working tree for phase 7.

The skill calls bump twice: once with `--dry-run` to show the user what will happen (input to phase 3 begin-confirmation), then once for real after the user confirms.

### Phase 2 — Notes (`notes.sh`)

Signature: `notes.sh > out.md`

Behavior:

```
1. Find last tag matching v* via `git describe --tags --match 'v*' --abbrev=0` (HEAD).
   If none (first release): use `git rev-list --max-parents=0 HEAD` (root commit).
2. List commits in range (last-tag..HEAD), parse subject as conventional commit:
   regex: `^(feat|fix|refactor|perf|chore|docs|test|build)(\([^)]+\))?:\s*(.*)$`
3. Group by type, headings in this order: Features, Fixes, Refactor, Performance, Other.
4. Skip commits with subjects starting `release:` (our own release commits).
5. Skip commits whose body contains `Co-Authored-By: Claude` if and only if the first line
   is generic — keep them, just don't double-attribute. (Heuristic: keep all by default;
   user edits if they want to drop noise.)
6. Output is a markdown document the user can edit:

   ## What's new in 1.0.1

   ### Features
   - feat(remote): add SHOW toggle to Settings → Remote (6ef8c38)

   ### Fixes
   - fix(animations): post-review polish on three sites (9ef101e)
```

The skill writes notes.sh stdout to `dist/release/{ver}/notes.md`, then opens it in the user's `$EDITOR` for review (or pipes to `cat` and prompts for accept/edit).

### Phase 3 — Build (`build.sh`)

Signature: `build.sh <version>`

Six sub-steps with per-step idempotency:

| Step | Command | Output | Skip if |
|---|---|---|---|
| 3.1 | `xcodebuild -scheme nusto -configuration Release -archivePath dist/build/<v>.xcarchive archive` (with `NUSTO_SERVER_BASE_URL=$(jq -r .publish.endpoint .release/credentials.json)` in env — see note below) | `dist/build/<v>.xcarchive/Info.plist` | xcarchive Info.plist exists |
| 3.2 | `xcodebuild -exportArchive -archivePath ... -exportOptionsPlist scripts/release/ExportOptions.plist -exportPath dist/release/<v>/` | `dist/release/<v>/Nusto.app` | .app exists |
| 3.3 | `ditto -c -k --keepParent dist/release/<v>/Nusto.app dist/release/<v>/notarize.zip` | notarize.zip | zip exists |
| 3.4 | `xcrun notarytool submit notarize.zip --keychain-profile nusto-notary --wait --output-format json` | `dist/release/<v>/.notarized` marker, capture submission id | `.notarized` exists |
| 3.5 | `xcrun stapler staple dist/release/<v>/Nusto.app` | embedded ticket | `xcrun stapler validate` exit 0 |
| 3.6 | `stapler validate` + `spctl --assess --type execute -vv` | stdout receipts | always run |

After 3.6 passes, also verify `plutil -p dist/release/<v>/Nusto.app/Contents/Info.plist | grep -E "BundleShortVersion|BundleVersion"` matches the bumped version. Mismatch aborts.

`notarize.zip` is **kept** until phase 4 deletes it (saves disk by not duplicating the .app contents).

#### `NUSTO_SERVER_BASE_URL` source

The Release configuration in `project.yml` requires this env var (enforced by `preBuildScripts` block, lines 78–94 of `project.yml`). The skill sources it from `.release/credentials.json` `publish.endpoint` — single source of truth: the server URL the .app phones home to is the same server the publish API call goes to. If the user wants the .app to talk to a different server than the publish endpoint, they edit `credentials.json` to add a separate `build.serverBaseUrl` field; for v1 the spec assumes the two are identical.

**`https://` requirement for Release builds.** The `preBuildScripts` block in `project.yml` (lines 81–94) refuses non-`https://` URLs in Release configuration. This means `publish.endpoint` must be an `https://` URL by the time the skill is exercised end-to-end — `http://localhost:3000` alone will fail the build with `"error: NUSTO_SERVER_BASE_URL must use https:// for Release builds"`.

For end-to-end testing before nusto-remote is deployed at a public `https://` URL, the user has two practical options (the skill itself does not pick one — both leave the existing project.yml untouched):

1. Tunnel localhost via `ngrok http 3000` and put the ngrok https URL in `publish.endpoint`.
2. Run nusto-remote on a dev server reachable via https.

Phase 0 emits a hard error if `publish.endpoint` is `http://`, instructing the user to use one of the above. The spec does **not** introduce a flag to bypass the https check — bypassing it would require editing `project.yml`, which is an explicit user decision, not a skill feature.

#### `ExportOptions.plist` (committed verbatim)

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>HGJDNP72M7</string>
  <key>signingStyle</key><string>manual</string>
  <key>destination</key><string>export</string>
</dict>
</plist>
```

#### Notarization failure handling

Step 3.4 returning `Invalid`:

1. Run `xcrun notarytool log <submission-id> --keychain-profile nusto-notary > dist/release/<v>/notarize.log`.
2. Print log path + first 30 lines.
3. Abort. Do not auto-retry; `Invalid` indicates a real signing/entitlement bug.

Common causes (logged in `docs/release-setup.md`):
- Embedded framework not Hardened-Runtime-signed
- Missing entitlement
- adhoc signature on a sub-binary

### Phase 4 — Package (`package.sh`)

Signature: `package.sh <version> [--with-dmg]`

```
1. Compute timestamp: date +%Y%m%d-%H%M (TZ=Asia/Shanghai).
2. Idempotency: if dist/release/<v>/Nusto-<v>-*.zip already exists, reuse that ts;
   if multiple match, abort (clean state required).
3. zip:
     ditto -c -k --keepParent dist/release/<v>/Nusto.app \
                              dist/release/<v>/Nusto-<v>-<ts>.zip
4. (--with-dmg only) dmg:
     STAGING=$(mktemp -d); cp -R Nusto.app "$STAGING/"; ln -s /Applications "$STAGING/Applications"
     hdiutil create -volname "Nusto <v>" -srcfolder "$STAGING" -ov -format UDZO \
                    dist/release/<v>/Nusto-<v>-<ts>.dmg
     rm -rf "$STAGING"
5. Compute sha256 for each output:
     shasum -a 256 Nusto-<v>-<ts>.zip Nusto-<v>-<ts>.dmg 2>/dev/null > sha256.txt
6. Delete intermediate notarize.zip.
```

Final `sha256.txt` format matches `shasum -a 256` standard:

```
<hex>  Nusto-1.0.1-20260505-1944.zip
<hex>  Nusto-1.0.1-20260505-1944.dmg
```

The Swift updater client does not read `sha256.txt`; the server's `release.sha256` field is the source of truth for verification. `sha256.txt` exists for human accounting and future GitHub-Releases mirror.

### Phase 5 — Upload (`upload.mjs`)

Signature: `upload.mjs <version> [--with-dmg]`

#### npm sub-project

`scripts/release/package.json`:

```json
{
  "name": "nusto-release-tools",
  "private": true,
  "type": "module",
  "dependencies": {
    "@ali/toolbox": "^0.3.5"
  }
}
```

`scripts/release/.npmrc`:

```
@ali:registry=https://registry.npm.alibaba-inc.com
```

#### Behavior

```
1. Load .release/credentials.json, instantiate Toolbox(creds.toolbox).
2. Read dist/release/<v>/upload-result.json if it exists; init {} otherwise.
3. For each artifact in [zip, dmg-if-with-dmg]:
   a. If upload-result.json[artifact].url already populated, skip.
   b. Otherwise: read file, call client.file.upload(`releases/macos/${basename}`, buf,
      { keepPath: true, forceCover: false }).
   c. Capture result.url. Read sha256 from sha256.txt.
   d. Merge into upload-result.json[artifact] = { filename, remotePath, url, sha256, size }.
4. Write upload-result.json atomically (write temp + rename).
```

`upload-result.json`:

```json
{
  "version": "1.0.1",
  "uploadedAt": "2026-05-05T19:50:13Z",
  "zip": {
    "filename": "Nusto-1.0.1-20260505-1944.zip",
    "remotePath": "releases/macos/Nusto-1.0.1-20260505-1944.zip",
    "url": "https://cdn.example/.../Nusto-1.0.1-20260505-1944.zip",
    "sha256": "9f3e4a1b...c0d2",
    "size": 31457280
  },
  "dmg": null
}
```

#### Failure handling

| Error | Handling |
|---|---|
| Network unreachable | Retry 3 times with exponential backoff (5s/15s/45s), abort on persistent failure |
| 401 / token invalid | Abort with "regenerate accessToken at fl-file platform" |
| 409 / duplicate | Abort with "remove dist/release/<v>/upload-result.json to retry with a fresh timestamp" |
| Entity too large | Abort. Phase 0 warns at >100 MB; investigate fl-file limits if hit. |

### Phase 6 — Publish (`publish.sh`)

Signature: `publish.sh <version>`

```bash
#!/usr/bin/env bash
set -euo pipefail
VERSION="$1"
DIR="dist/release/$VERSION"

TOKEN=$(jq -r '.publish.token' .release/credentials.json)
ENDPOINT=$(jq -r '.publish.endpoint' .release/credentials.json)
URL=$(jq -r '.zip.url' "$DIR/upload-result.json")
SHA=$(jq -r '.zip.sha256' "$DIR/upload-result.json")
NOTES=$(cat "$DIR/notes.md")

# Resolve min_supported_version + channel via Q4 fallback chain
MIN_VER=$(./scripts/release/lib/resolve-min-ver.sh "$ENDPOINT" "$TOKEN")
CHANNEL=$(./scripts/release/lib/resolve-channel.sh)  # always "stable" in v1

BODY=$(jq -n \
  --arg v "$VERSION" --arg url "$URL" --arg sha "$SHA" \
  --arg n "$NOTES" --arg mv "$MIN_VER" --arg ch "$CHANNEL" \
  '{platform:"macos", arch:"universal", channel:$ch, version:$v,
    download_url:$url, sha256:$sha, notes:$n,
    min_supported_version:$mv, mandatory:false}')

RESP=$(curl -sS -X POST "$ENDPOINT/api/v1/releases" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -w "\n%{http_code}" \
  -d "$BODY")

# Parse status, handle 409 dup vs new, write .release/state.json on success
```

Min-version resolution (`lib/resolve-min-ver.sh`):

```
1. curl -sS --max-time 3 ${endpoint}/api/v1/releases/latest?platform=macos&arch=universal&channel=stable
   → 200 + non-null data → echo data.min_supported_version
   → 200 + null OR network failure → fall through
2. jq -r '.lastMinSupportedVersion' .release/state.json (if file exists)
   → fall through if missing/null
3. Print error + abort, asking user to set minVersion via CLI flag (future) or env var
```

#### Failure handling

| HTTP / outcome | Handling |
|---|---|
| 200 | Write `.release/state.json`, proceed to phase 7 |
| 400 | Abort, dump body |
| 401 | Abort: "check publish.token in .release/credentials.json" |
| 409 dup, sha256+url match latest | Treat as success (idempotent retry), proceed to phase 7 |
| 409 dup, mismatch | Abort, surface diff between local artifact and server record |
| 5xx | Retry 3 times (5s/15s/45s), abort on persistent |
| Network unreachable | Abort: "is nusto-remote running on $ENDPOINT?" |

### Phase 7 — Finalize (commit + tag + push)

Run only after phase 6 returns 200 (or 409-match). Inline in the skill — no dedicated script — so Claude has full visibility.

```bash
git add project.yml nusto.xcodeproj/project.pbxproj
git commit -m "release: v<v> (build <b>)" -m "$(cat dist/release/<v>/notes.md)"
git tag -a v<v> -m "Release v<v>"
git push --atomic origin master v<v>
```

`--atomic` ensures master + tag push together. If GitLab rejects atomic (rare), the skill falls back to `push origin v<v>` first then `push origin master`, with a printed warning.

#### Failure handling

| Failure | Handling |
|---|---|
| pre-commit hook rejects | Surface hook output, abort. User fixes hook issue, re-runs `/release`; phase 0 detects "all artifacts present + commit not yet made" and resumes from phase 7. |
| push rejected (remote ahead) | `git pull --rebase`, retry push. |
| tag already exists locally | Should be impossible (phase 0 + phase 6 would have caught). Abort, manual intervention. |

## State File: `.release/state.json`

Updated atomically after phase 6 success (writes go to a temp file, then `mv`):

```json
{
  "lastVersion": "1.0.1",
  "lastBuild": 2,
  "lastChannel": "stable",
  "lastMinSupportedVersion": "1.0.0",
  "lastReleaseId": "rel_01HXYZ...",
  "lastDownloadUrl": "https://cdn.example/...",
  "lastSha256": "9f3e4a1b...",
  "lastPublishedAt": "2026-05-05T19:55:13Z"
}
```

Used by:
- Phase 0 residual-detection (does the dirty yml match a known prior version?)
- Phase 1 cross-check between yml-current and last-shipped (catches "you forgot to bump and re-shipped")
- Phase 6 min-version fallback (Q4 second tier)

Never read by Claude or any human-facing flow; purely a script-side cache.

## Credentials: `.release/credentials.json`

Schema:

```json
{
  "toolbox": {
    "accessToken": "<fl-file accessToken>",
    "baseKey": "nusto",
    "projectId": "287",
    "userId": "jike.yjk",
    "nickName": "驱影"
  },
  "publish": {
    "endpoint": "http://localhost:3000",
    "token": "<NUSTO_RELEASE_PUBLISH_TOKEN>"
  }
}
```

`credentials.example.json` is committed with **placeholder strings only** — no real accessToken or token values. Real values go only into `.release/credentials.json`, which is gitignored.

The implementation phase will:
1. Create `.release/credentials.json` with the real toolbox values the user provided in the brainstorm (accessToken, baseKey, projectId, userId, nickName).
2. Generate a random `NUSTO_RELEASE_PUBLISH_TOKEN` via `openssl rand -hex 32`, print it once to the user, and write it into both `.release/credentials.json`'s `publish.token` AND a documented place where the user can set it as an env var when launching nusto-remote.
3. Add `.release/credentials.json` and `.release/state.json` to `.gitignore` immediately, before the values land on disk.

## Server-Side Changes (`nusto-remote`)

### Schema additions

`src/server/services/releaseService.ts`:

```typescript
export interface ReleaseRepository {
  insert(release: ReleaseRecord): Promise<void>;
  list(): Promise<ReleaseRecord[]>;
  findLatest(query: { platform: ReleasePlatform; arch: ReleaseArch; channel: ReleaseChannel }): Promise<ReleaseRecord | null>;
  revoke(id: string, revokedAt: string): Promise<void>;
}
```

Both `InMemoryReleaseRepository` and `PostgresReleaseRepository` (in `db/repositories.ts`) implement the new method. Postgres version: `SELECT * FROM releases WHERE platform=$1 AND arch=$2 AND channel=$3 AND revoked_at IS NULL ORDER BY published_at DESC LIMIT 1`.

`ReleaseService` gains:

```typescript
async findLatest(query: ...): Promise<ReleaseRecord | null> {
  return this.repository.findLatest(query);
}
```

`publish()` already exists and is reused.

### Auth helper

`src/server/http/auth.ts` (or whichever module owns `requireMac`):

```typescript
import { timingSafeEqual } from "node:crypto";

export function requireReleasePublisher(app: AppContext, request: FastifyRequest): void {
  const token = parseBearerToken(request);
  const expected = app.config.NUSTO_RELEASE_PUBLISH_TOKEN;

  if (!expected) {
    throw new AppError(ErrorCode.RELEASE_PUBLISH_DISABLED,
      "Release publish endpoint is not enabled on this server", 503);
  }

  const a = Buffer.from(token ?? "");
  const b = Buffer.from(expected);
  if (a.length !== b.length || !timingSafeEqual(a, b)) {
    throw new AppError(ErrorCode.RELEASE_PUBLISH_UNAUTHORIZED,
      "Invalid release publisher token", 401);
  }
}
```

### Routes

```typescript
app.post("/api/v1/releases", async (request) => {
  requireReleasePublisher(app, request);
  const input = parseRequestBody(ReleasePublishRequestSchema, request.body, ...);
  const release = await app.services.releases.publish({
    platform: input.platform,
    arch: input.arch,
    channel: input.channel,
    version: input.version,
    downloadUrl: input.download_url,
    sha256: input.sha256,
    notes: input.notes,
    minSupportedVersion: input.min_supported_version,
    mandatory: input.mandatory
  });
  return { ok: true, data: serializeRelease(release) };
});

app.get("/api/v1/releases/latest", async (request) => {
  requireReleasePublisher(app, request);
  const query = parseRequestQuery(ReleaseLatestQuerySchema, request.query, ...);
  const release = await app.services.releases.findLatest(query);
  return { ok: true, data: release ? serializeRelease(release) : null };
});
```

`serializeRelease` is a small helper that maps `ReleaseRecord` to the snake_case JSON shape the client expects (`download_url`, `min_supported_version`, etc.) — likely already exists for the `/check` route response; if not, factor out.

### Zod schemas

In `src/shared/protocol.ts`:

```typescript
export const ReleasePublishRequestSchema = z.object({
  platform: z.enum(["macos"]),
  arch: z.enum(["universal", "arm64", "x64"]),
  channel: z.enum(["stable", "beta", "canary"]),
  version: z.string().regex(/^\d+\.\d+\.\d+$/),
  download_url: z.string().url(),
  sha256: z.string().regex(/^[0-9a-f]{64}$/),
  notes: z.string().min(1),
  min_supported_version: z.string().regex(/^\d+\.\d+\.\d+$/),
  mandatory: z.boolean()
});

export const ReleaseLatestQuerySchema = z.object({
  platform: z.enum(["macos"]),
  arch: z.enum(["universal", "arm64", "x64"]),
  channel: z.enum(["stable", "beta", "canary"])
});
```

### Error codes

In `src/shared/errors.ts` (where existing `RELEASE_CHECK_INVALID` lives):

```typescript
RELEASE_PUBLISH_DISABLED = "RELEASE_PUBLISH_DISABLED",       // 503
RELEASE_PUBLISH_UNAUTHORIZED = "RELEASE_PUBLISH_UNAUTHORIZED", // 401
RELEASE_PUBLISH_INVALID = "RELEASE_PUBLISH_INVALID",          // 400
RELEASE_PUBLISH_DUPLICATE = "RELEASE_PUBLISH_DUPLICATE",      // 409
```

### Config

`src/server/config.ts`:

```typescript
NUSTO_RELEASE_PUBLISH_TOKEN: z.string().min(32).optional()
```

Optional so existing deployments that don't enable publishing continue to work; access without the env set returns 503 with `RELEASE_PUBLISH_DISABLED`.

### Tests

Add to `tests/server/release.test.ts` (or wherever the existing `/check` tests live):

- `POST /api/v1/releases` without auth → 401
- `POST /api/v1/releases` with auth, valid body → 200, record persisted, retrievable via `/check` and `/latest`
- `POST /api/v1/releases` with same (platform, arch, channel, version) → 409
- `GET /api/v1/releases/latest` with no record → 200, `data: null`
- `GET /api/v1/releases/latest` with multiple records, different versions → returns highest

## Skill Definition: `.claude/skills/release/SKILL.md`

Frontmatter:

```yaml
---
name: release
description: Run the full macOS packaging + publishing pipeline. Use when the user says "/release", "发版", "打包发布", "出 dmg", or otherwise asks to ship a new build.
---
```

Body covers (concrete content drafted in implementation):

1. **When to invoke** — trigger phrases, scope (this is a one-shot pipeline, not a recurring task).
2. **Process** — list of phases with the script invocation per phase, plus the up-front begin-confirmation prompt format.
3. **The begin confirmation** — exact string to show user. Includes: bumping X.Y.Z(b) → X.Y.Z'(b'), notes summary, channel, min_supported_version (resolved per Q4), upload zip / zip+dmg, server endpoint. Single y/n/edit response.
4. **Phase failure handling** — surface stderr, do not auto-retry except where explicitly noted (5xx retries in publish, network retries in upload).
5. **Constraints**:
   - Never skip a phase 0 failure
   - Never execute write operations before begin-confirmation: no `xcodegen generate`, no git ops, no upload, no publish
   - Never modify `.release/credentials.json` or `.release/state.json` directly — only scripts write them
   - Never auto-retry a notarization Invalid; require user inspection

## First-Run vs Subsequent Runs

| Concern | First run | Subsequent |
|---|---|---|
| `MARKETING_VERSION` in yml | Absent → bump-version writes `1.0.0 (1)` and asks confirm | Present → bump-version reads and proposes +1 |
| `.release/state.json` | Absent → phase 6 falls through Q4 chain to error/prompt | Present → reads cached lastMinSupportedVersion |
| `.release/credentials.json` | Absent → phase 0 writes template from example, aborts asking user to set publish.token | Present |
| `scripts/release/node_modules/` | Absent → phase 0 runs `npm install` | Present |
| Server `releases` table | Empty → publish proceeds, /latest returns null | Has rows |
| Notarization keychain profile | Must already exist (set up in `docs/release-setup.md` Step 4) | Present |
| Developer ID cert | Must already be in keychain (Step 2) | Present |

The "first run" path is only meaningfully different in the version-bump and credentials-template steps. Everything else is created on demand.

## Failure Recovery Model

Every phase is idempotent. Re-running `/release` after any failure walks back through phase 0, which detects partial state and either auto-resumes or prompts.

| Phase failed | Detected by phase 0 via | Resume strategy |
|---|---|---|
| 0 (pre-bump) | n/a | Fix issue, re-run from 0 |
| 1 (bump applied, nothing else) | Working tree dirty on yml/pbxproj only | Prompt: continue or revert |
| 2 (notes drafted, nothing else) | dist/release/<v>/notes.md exists | Reuse, prompt for edit |
| 3 (build, sub-step) | Per-step markers in dist/build and dist/release | bash script jumps to first incomplete step |
| 4 (package partial) | Final zip/dmg presence in dist/release/<v>/ | bash script reuses or completes missing |
| 5 (upload partial) | upload-result.json with missing artifact URLs | upload.mjs uploads only the missing |
| 6 (publish) | No persistent local state — server is the truth | Re-POST; 409-match means success |
| 7 (finalize) | state.json present + commit absent + push absent | Skill resumes commit/tag/push |

The user never edits intermediate files manually unless explicitly told to (e.g. "remove `upload-result.json` to force re-upload"). Recovery is "just re-run `/release`".

## Testing Plan

### Unit / integration tests

- `nusto-remote`: tests above (publish, duplicate, latest empty, latest non-empty, auth).
- `bump-version.sh`: shell unit test with fixtures — first-run path, patch bump, minor bump, explicit override, missing yml.
- `notes.sh`: fixture repo, run against it, snapshot output.

### End-to-end smoke

After implementation, run `/release` locally against:

1. Local nusto-remote (`pnpm dev` with `NUSTO_RELEASE_PUBLISH_TOKEN` set).
2. Real fl-file CDN (real upload — credentials are scoped to nusto baseKey).
3. Real Apple notary (the user's existing `nusto-notary` keychain profile).

Expected: a new tag `v1.0.1` (or next) lands on origin/master, `dist/release/1.0.1/` contains the artifacts, the server has a corresponding row, and `curl ${endpoint}/api/v1/releases/latest?...` returns it.

Failure modes to manually verify:
- Kill `notarytool` mid-wait → re-run resumes from notarize step.
- Manually delete `upload-result.json.zip.url` after upload → re-run re-uploads only zip.
- Manually delete the server row → re-run hits 200 again, idempotent from publish's perspective (a new row is created — note: this is a known limitation; the previous row's URL is now orphaned in the CDN but server treats this as new).

## Future Work (out of scope for v1)

- GitHub Releases mirror (parallel upload + sha256 sidecar files).
- DMG notarization for installer-style DMGs containing scripts.
- `--dry-run` mode for the whole skill (build + package without upload/publish).
- `--channel beta|canary` flag on `/release`.
- `revoke` flow (mark old release as deprecated server-side).
- CI integration: a GitHub Actions / GitLab CI workflow that calls the same scripts on tag push.
- Custom DMG layout (background image, .app icon position) using `create-dmg` npm tool.
- Telemetry: post a Slack/feishu webhook on successful publish.
- min_supported_version automatic bump on breaking changes (parse a `BREAKING:` marker in commit footer).

## Open Questions Resolved During Brainstorm

For traceability — if you re-read this spec in 6 months, here is what was on the table and what we picked:

- **md5 vs sha256:** sha256, because the existing client and server both already use it.
- **fl-file accessibility:** confirmed externally accessible; no GitHub Releases for v1.
- **Manual Xcode UI vs scripted:** scripted (B1).
- **Tag timing:** after publish succeeds, atomic with the bump commit.
- **Release notes source:** auto from git log + user edit.
- **Phase order:** bump (uncommitted) → notes → build → package → upload → publish → commit + tag.
- **Confirmation granularity:** single up-front "begin" confirmation; per-phase only on failure.
- **DMG notarization:** no, only the inner .app.
- **Skill location:** `.claude/skills/release/SKILL.md`.
- **Naming:** `Nusto-<v>-<YYYYMMDD-HHMM>.{zip,dmg}` in Asia/Shanghai.
- **Credentials:** `.release/credentials.json`, gitignored, with committed `.example.json` template.
- **Server publish auth:** new env `NUSTO_RELEASE_PUBLISH_TOKEN`, bearer + timingSafeEqual.
- **State cache:** `.release/state.json`, written after each successful publish, fallback for min-version resolution behind server `/latest`.
- **Server endpoints:** add `POST /api/v1/releases` and `GET /api/v1/releases/latest`; service gains `findLatest`.
