---
date: 2026-05-05
status: draft (pending user review)
audience: future implementers, writing-plans agent
related_endpoint: POST /api/v1/mac/heartbeat
---

# Nusto Heartbeat and Self-Updater Design

## Summary

Add a Mac-side heartbeat service for anonymous daily-active-device counting, app version distribution, server-directed heartbeat intervals, and update discovery. Pair it with a self-built updater that downloads a signed Nusto app zip in the background, verifies it, stages it, then shows a right-titlebar update button so the user can explicitly install and relaunch.

Heartbeat is always enabled in V1 and does not expose an opt-out setting. It must not upload user content, terminal output, file paths, command-line arguments, or workspace metadata.

## Confirmed Decisions

- Use `POST /api/v1/mac/heartbeat`.
- Keep heartbeat and updater separate:
  - `HeartbeatController` handles identity, scheduling, request construction, response parsing, and update discovery.
  - `UpdateController` handles download, verification, staging, titlebar state, and user-triggered install.
- Reuse `SettingsModel.Remote.serverBaseURL` for heartbeat, remote registration, and update downloads discovered from the same backend.
- `SettingsModel.Remote.serverBaseURL` defaults:
  - Debug: `http://localhost:3000`.
  - Release: injected by build configuration, for example `NUSTO_SERVER_BASE_URL`.
  - Release builds fail if the production base URL is missing.
- Anonymous heartbeat is enabled by default and has no V1 settings toggle.
- `installation_id` is required, generated on first launch, and stored in Application Support JSON, not Keychain and not `settings.json`.
- App startup sends one heartbeat immediately.
- Later heartbeats run on a timer using `heartbeat_interval_seconds`; default is 3600 seconds.
- App active/inactive transitions do not pause, resume, or trigger extra heartbeat calls.
- If a Mac access token exists, heartbeat includes `Authorization: Bearer {mac_access_token}`.
- If `mac_device_id` exists, heartbeat includes it in the request body.
- Self-updater V1 only supports a zip containing `Nusto.app`.
- The app downloads updates immediately after heartbeat reports a valid newer version.
- The update button appears only after the zip is downloaded, hash-checked, unzipped, bundle-checked, and signature-checked.
- Installation is user-initiated. Nusto must not silently install updates.
- `mandatory` and `min_supported_version` make the update prompt stronger, but do not block local or remote usage.
- No Sparkle, no dmg flow, no delta updates, and no silent install in V1.

## Goals

1. Let the cloud count daily active Mac installations using a stable anonymous identity.
2. Let the cloud track current app version, build number, OS, architecture, channel, locale, timezone, and coarse feature flags.
3. Preserve the same `installation_id` before and after remote registration.
4. Let the cloud return server-directed heartbeat intervals.
5. Let the cloud advertise available app updates through the heartbeat response.
6. Download and verify updates in the background so the install action is ready when shown.
7. Keep install under explicit user control.
8. Keep the updater safe enough for a self-built V1 by validating transport, hash, bundle identity, and code signature.

## Non-Goals

- No opt-out UI for heartbeat in V1.
- No upload of user content, terminal text, workspace paths, command-line arguments, or file metadata.
- No App Store update path.
- No Sparkle integration.
- No dmg installer flow.
- No patch or delta update format.
- No automatic or silent update installation.
- No forced blocking of local app usage when an update is mandatory.
- No server-side database implementation in the Mac repo.

## Heartbeat Request

The Mac sends:

```json
{
  "protocol_version": 1,
  "installation_id": "inst_01HX...",
  "mac_device_id": "mac_...",
  "app_version": "0.1.0",
  "build_number": "42",
  "platform": "macos",
  "arch": "arm64",
  "channel": "stable",
  "os_version": "14.5",
  "locale": "zh-Hans-CN",
  "timezone": "Asia/Shanghai",
  "features": {
    "remote_pairing": true,
    "release_check": true
  },
  "metadata": {}
}
```

Required fields:

- `protocol_version`
- `installation_id`
- `app_version`
- `platform`
- `arch`
- `channel`

Optional fields:

- `mac_device_id`
- `build_number`
- `os_version`
- `locale`
- `timezone`
- `features`
- `metadata`

V1 field sources:

- `protocol_version`: constant `1`.
- `installation_id`: `InstallationIdentityStore`.
- `mac_device_id`: `SettingsModel.Remote.macDeviceId` when present.
- `app_version`: `CFBundleShortVersionString`, fallback `dev`.
- `build_number`: `CFBundleVersion`, fallback omitted or `dev`.
- `platform`: constant `macos`.
- `arch`: runtime architecture, such as `arm64` or `x86_64`.
- `channel`: build value, default `stable`.
- `os_version`: `ProcessInfo.processInfo.operatingSystemVersion`.
- `locale`: current locale identifier.
- `timezone`: current timezone identifier.
- `features.remote_pairing`: true when the remote module is available.
- `features.release_check`: true.
- `metadata`: `{}`.

## Heartbeat Response

No update:

```json
{
  "ok": true,
  "data": {
    "server_time": "2026-05-05T10:00:00.000Z",
    "heartbeat_interval_seconds": 3600,
    "update": {
      "update_available": false
    }
  }
}
```

Update available:

```json
{
  "ok": true,
  "data": {
    "server_time": "2026-05-05T10:00:00.000Z",
    "heartbeat_interval_seconds": 3600,
    "update": {
      "update_available": true,
      "version": "0.2.0",
      "download_url": "https://downloads.example.com/nusto-0.2.0.zip",
      "sha256": "...",
      "mandatory": false,
      "min_supported_version": "0.1.0",
      "notes": "Release notes",
      "published_at": "2026-05-05T09:00:00.000Z"
    }
  }
}
```

The Mac treats missing or invalid update fields as "no installable update". It should keep heartbeat healthy even when an update payload is malformed.

## Authentication

Heartbeat supports two modes:

- Registered Mac:
  - Add `Authorization: Bearer {mac_access_token}`.
  - Include `mac_device_id` in the request body when available.
- Anonymous Mac:
  - Omit authorization.
  - Send `installation_id` and client fields.

If the service returns `MAC_UNAUTHORIZED` or another auth error, heartbeat records the error for diagnostics but does not clear remote credentials. Credential recovery remains owned by the remote registration flow.

## Installation Identity

Add `InstallationIdentityStore`.

Responsibilities:

- Read and write a small JSON file in Application Support.
- Generate an id with an `inst_` prefix when missing.
- Preserve the id across app launches.
- Avoid placing the id in `settings.json`.
- Allow isolated test directories.

Suggested file:

```text
~/Library/Application Support/Nusto/installation.json
```

Suggested JSON:

```json
{
  "installation_id": "inst_01HX...",
  "created_at": "2026-05-05T10:00:00.000Z"
}
```

If the file is corrupt, generate a new id and atomically replace it. This may split DAU identity for that installation, but it is safer than blocking app launch.

## Scheduling

`HeartbeatController` starts with app startup.

Behavior:

1. Send one heartbeat immediately after startup.
2. Schedule the next heartbeat using the current interval.
3. Default interval is 3600 seconds.
4. If the server returns a valid positive `heartbeat_interval_seconds`, use it for future scheduling.
5. Clamp unreasonable intervals to a safe range to avoid tight loops or multi-day silence.
6. Do not observe app active/inactive state.
7. Do not trigger extra heartbeats on foreground/background transitions.
8. On request failure, keep the current interval and try again on the next scheduled tick.

The timer should be invalidated when the controller is deallocated.

## Architecture

### `HeartbeatClient`

Protocol-only HTTP layer.

Responsibilities:

- POST the heartbeat request to `/api/v1/mac/heartbeat`.
- Apply bearer token when provided.
- Reuse the existing snake-case JSON envelope conventions from `RemoteProtocol`.
- Decode the heartbeat response.
- Surface transport, HTTP, envelope, and remote error failures.

It must not know about timers, update downloads, SwiftUI, or AppKit.

### `HeartbeatController`

App-level coordinator.

Responsibilities:

- Own heartbeat scheduling.
- Pull current remote settings from `SettingsModel.Remote`.
- Pull app/build/environment facts from a small provider for testability.
- Get or create `installation_id`.
- Send heartbeat through `HeartbeatClient`.
- Store the latest server time, latest interval, and latest diagnostic error.
- Pass valid update descriptions to `UpdateController`.

It should be held by `AppModel` alongside `remote`, `quotaPoller`, and other app-level services.

### `UpdateController`

Updater coordinator.

Responsibilities:

- Receive update descriptions from heartbeat.
- Compare update version against the current app version.
- Ignore already handled or stale update descriptions.
- Start an immediate background download for valid new versions.
- Verify download URL, sha256, zip structure, bundle id, and code signature.
- Stage the verified `Nusto.app`.
- Publish install state for titlebar UI and settings/about diagnostics.
- Run the explicit install-and-relaunch flow after user confirmation.

It should not create heartbeat requests or know the server schedule.

## Update Validation

An update is installable only when all checks pass:

- `update_available` is true.
- `version` exists and is newer than the current app version.
- `download_url` exists and uses `https`.
- `sha256` exists and matches the downloaded bytes.
- The download is a zip file.
- The zip extracts to a candidate `Nusto.app`.
- `Nusto.app/Contents/Info.plist` exists.
- Candidate bundle id matches the current app bundle id.
- Candidate app signature is valid.
- Candidate Team ID or signing identity matches the current app or an explicitly allowed build configuration value.

If any check fails:

- Do not show the titlebar install button.
- Remove the invalid staging artifact when practical.
- Preserve the running app.
- Record an updater error state visible to diagnostics or About/Settings.

The sha256 check is necessary but not sufficient. The signature check is required because the hash comes from the same server response that announces the update.

## Update State

Suggested state model:

```swift
enum UpdateState: Equatable {
    case idle
    case checking
    case downloading(version: String)
    case verifying(version: String)
    case readyToInstall(UpdateReady)
    case installing(version: String)
    case failed(UpdateFailure)
}
```

`UpdateReady` should contain:

- current version
- target version
- notes
- mandatory flag
- min supported version
- staged app URL
- published date

`mandatory` and `min_supported_version` affect presentation:

- Show stronger copy such as "Required update".
- Add a warning badge to the titlebar update button.
- Do not block local terminal work.
- Do not disable remote features in V1.

## Install Flow

When the update is ready:

1. Titlebar shows the update button.
2. User clicks it.
3. UI shows confirmation with current version, target version, notes, and required-update status.
4. User clicks `Install and Relaunch`.
5. Nusto starts an external helper script or helper process.
6. The helper waits for the current Nusto process to exit.
7. The helper replaces the current app bundle with the staged app.
8. The helper launches the new app.

The helper must avoid destructive deletion before the staged app is validated. If replacement fails, the current app should remain usable. A failed install may leave staging files for retry or cleanup.

## Titlebar UI

Add a third titlebar accessory item next to the existing Quota and Remote items.

Behavior:

- Hidden for `idle`, `checking`, `downloading`, `verifying`, and non-installable failures.
- Visible only for `readyToInstall`.
- Shows a compact icon button with tooltip such as `Install Nusto 0.2.0`.
- Shows a warning badge when the update is mandatory or current version is below `min_supported_version`.
- Opens a small confirmation popover or panel.

The titlebar width calculation must account for Quota, Remote, and Update combinations without changing Quota or Remote behavior.

## Settings and Diagnostics

V1 does not add a heartbeat opt-out.

About or Settings may show lightweight update diagnostics:

- Current version/build.
- Last heartbeat time.
- Last heartbeat error.
- Update download or verification failure.
- Ready update version when available.

This diagnostic surface is secondary. The primary user-visible update entry is the right-titlebar button once an update is ready to install.

## Build Configuration

Add a build setting or generated Info.plist value for server base URL defaults.

Required behavior:

- Debug defaults to `http://localhost:3000`.
- Release reads the injected production URL.
- Release builds fail when the production URL is missing.
- Runtime settings still use one shared `SettingsModel.Remote.serverBaseURL`.

Suggested setting name:

```text
NUSTO_SERVER_BASE_URL
```

`SettingsModel.Remote.defaults` should derive its `serverBaseURL` from build configuration rather than hard-coding a single value for all configurations.

## Error Handling

Heartbeat:

- Network failures do not show user-facing alerts.
- Invalid responses do not crash or stop scheduling.
- Auth errors do not clear remote registration.
- Latest error can be stored for diagnostics.

Updater:

- Download failure returns to a retryable failed state.
- Hash mismatch prevents staging.
- Zip extraction failure prevents staging.
- Bundle id mismatch prevents install.
- Signature mismatch prevents install.
- Install failure preserves the current app and records an error.

## Privacy Rules

Heartbeat must never include:

- Terminal contents.
- AI prompts or responses.
- File paths.
- Workspace names.
- Shell history.
- Command-line arguments.
- Environment variables.
- Git remotes.
- User-entered invite tokens.

`metadata` remains `{}` in V1.

## Testing

Add focused tests:

- `HeartbeatClientTests`
  - Encodes snake-case body fields.
  - Sends anonymous heartbeat without authorization.
  - Sends registered heartbeat with bearer authorization.
  - Decodes no-update response.
  - Decodes update-available response.
  - Maps remote error envelopes.
- `InstallationIdentityStoreTests`
  - Generates id on first read.
  - Persists id across store instances.
  - Replaces corrupt JSON with a new id.
  - Supports isolated test directories.
- `HeartbeatControllerTests`
  - Sends startup heartbeat.
  - Uses default 3600-second interval.
  - Applies server interval for future ticks.
  - Does not require remote registration.
  - Passes valid update descriptions to `UpdateController`.
- `UpdateControllerTests`
  - Ignores same or older versions.
  - Rejects non-https download URLs.
  - Rejects missing sha256.
  - Rejects sha256 mismatch.
  - Rejects malformed zip structure.
  - Rejects bundle id mismatch.
  - Rejects signature mismatch.
  - Enters ready state only after all validation passes.
- `SettingsModelTests`
  - Covers Debug and Release server URL default strategy as testable configuration.
- Titlebar presentation tests
  - Hidden before ready.
  - Visible when ready.
  - Shows required-update attention state.

## Open Implementation Notes

- Prefer small providers for bundle info, OS info, locale/timezone, architecture, and build configuration so tests do not depend on the host environment.
- Use atomic writes for identity and staging metadata.
- Use a dedicated Application Support subdirectory for downloads and staging.
- Clean old staged updates when a newer version supersedes them.
- Keep updater implementation isolated enough that Sparkle could replace it later if the self-built path becomes too costly.
