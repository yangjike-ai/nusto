# Release Setup

This document is for Nusto maintainers who publish signed macOS builds.
End users should download the latest notarized build from GitHub Releases.

Nusto's public release flow has three separate responsibilities:

1. Build, sign, notarize, staple, and package the macOS app locally.
2. Upload the zip/dmg artifacts to a draft GitHub Release.
3. Publish the release metadata to `nusto-remote`, then publish the GitHub Release.

The app updater still receives version policy from `nusto-remote`; GitHub Releases only hosts downloadable assets.

## One-Time Requirements

- macOS with Xcode command line tools.
- `xcodegen`, `jq`, and `gh`.
- A Developer ID Application certificate installed in the login keychain.
- A valid `notarytool` keychain profile named `nusto-notary`.
- GitHub CLI authenticated with write access to the release repository.
- A deployed `nusto-remote` server with `NUSTO_RELEASE_PUBLISH_TOKEN` configured.

Install common tools:

```sh
brew install gh jq xcodegen
gh auth login
```

Verify local Apple signing:

```sh
security find-identity -p codesigning -v | grep "Developer ID Application"
xcrun notarytool history --keychain-profile "nusto-notary" | head -20
```

If you are setting up notarization from scratch, create an App Store Connect API key and store it:

```sh
mkdir -p ~/.appstoreconnect/private_keys
mv ~/Downloads/AuthKey_*.p8 ~/.appstoreconnect/private_keys/
chmod 600 ~/.appstoreconnect/private_keys/AuthKey_*.p8

xcrun notarytool store-credentials "nusto-notary" \
  --key ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8 \
  --key-id <KEY_ID> \
  --issuer <ISSUER_ID>
```

The public project does not hard-code a maintainer Apple Team ID. Forks that publish their own builds should set their team ID only in the local credentials file.

If you permanently change project signing settings, update `project.yml` and regenerate `nusto.xcodeproj/project.pbxproj` with `xcodegen generate`.

## Credentials File

Create a local credentials file. It is ignored by git.

```sh
cp .release/credentials.example.json .release/credentials.json
chmod 600 .release/credentials.json
```

Fill in:

```json
{
  "apple": {
    "teamId": "ABCDE12345"
  },
  "github": {
    "repository": "OWNER/nusto"
  },
  "publish": {
    "endpoint": "https://nusto-remote.alibaba-inc.com",
    "token": "server publish token"
  }
}
```

`github.repository` is the GitHub repo that owns the release assets. The `publish` block is used only to register the release with `nusto-remote`.

## Release Flow

Run the preflight:

```sh
./scripts/release/preflight.sh
```

Preview the next version and draft notes:

```sh
./scripts/release/bump-version.sh --dry-run
./scripts/release/notes.sh <next-version> > /tmp/nusto-release-notes.md
```

Bump, build, and package:

```sh
./scripts/release/bump-version.sh
./scripts/release/build.sh <next-version>
mkdir -p dist/release/<next-version>
cp /tmp/nusto-release-notes.md dist/release/<next-version>/notes.md
./scripts/release/package.sh <next-version> --with-dmg
```

Commit and push the version bump before creating the GitHub Release. GitHub Releases are tag-based, so the tag must exist on the remote before assets are uploaded.

```sh
git add project.yml nusto.xcodeproj/project.pbxproj
git commit -m "release: v<next-version> (build <next-build>)" \
  -m "$(cat dist/release/<next-version>/notes.md)"
git tag -a v<next-version> -m "Release v<next-version>"
git push origin HEAD v<next-version>
```

Upload assets to a draft GitHub Release, publish the record to `nusto-remote`, then publish the GitHub Release:

```sh
./scripts/release/upload-github.sh <next-version> --with-dmg
./scripts/release/publish.sh <next-version>
./scripts/release/finalize-github-release.sh <next-version>
```

If `publish.sh` fails, leave the GitHub Release as a draft until the server-side record succeeds.
