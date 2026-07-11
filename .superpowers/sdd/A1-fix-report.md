# A1 Fix Report

## Scope

- Replaced the shallow performance-fixture isolation test with coverage of the bootstrap path actually used by `AppDelegate`.
- Covered harness enable/disable resolution, exact isolated root selection, warm-ten `AppModel` injection, isolated workspace/settings persistence, isolated startup-language loading, and byte-for-byte preservation of the injected user workspace/settings files.
- Made Profile use the Release-equivalent runtime server policy, configured its production/empty-debug URLs, regenerated `nusto.xcodeproj`, and kept build scripts gated strictly to `CONFIGURATION == Release`.

## Red evidence

Before production changes, the new tests failed for the intended missing behavior:

```text
PerformanceFixtureTests.swift:61:25: error: cannot find 'AppBootstrap' in scope
PerformanceFixtureTests.swift:98:25: error: cannot find 'AppBootstrap' in scope
ServerConfigurationTests.swift:97:54: error: type 'ServerConfiguration' has no member 'resolveServerBaseURL'
ServerConfigurationTests.swift:110:43: error: type 'ServerConfiguration' has no member 'resolveServerBaseURL'
```

Commands:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/PerformanceFixtureTests test
```

The XCTest target compiles all test sources, so the Profile tests were temporarily removed after their red compile and the same command was rerun to independently capture the `AppBootstrap` red compile. No production implementation existed for either run.

## Green evidence

Project regeneration:

```bash
./scripts/regenerate-xcodeproj.sh
```

Focused A1, server configuration, and migration tests:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' \
  -only-testing:nustoTests/PerformanceFixtureTests \
  -only-testing:nustoTests/ServerConfigurationTests \
  -only-testing:nustoTests/WorkspacePersistenceMigrationTests test
```

Result: `** TEST SUCCEEDED **`; 17 tests executed with 0 failures (4 fixture, 9 server configuration, 4 migration).

Unsigned optimized performance-harness build:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Profile -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) PERFORMANCE_HARNESS' build
```

Result: `** BUILD SUCCEEDED **`. The Swift command contained `-O` and `-DPERFORMANCE_HARNESS`. Existing unrelated Swift/Ghostty warnings remain.

Profile configuration checks:

```text
CONFIGURATION = Profile
SWIFT_OPTIMIZATION_LEVEL = -O
NUSTO_SERVER_BASE_URL = https://remote.nusto.top
```

Built `Info.plist` values:

```text
NustoBuildConfiguration = Profile
NustoServerBaseURL = https://remote.nusto.top
NustoDebugServerBaseURL = <empty>
```

Both build-script branches in `project.yml` remain guarded by exact `CONFIGURATION == Release` checks.

## Commit

Implementation commit: `d82ca9d07081f3cd868d94aca5d933f7adf14e10` (`fix: verify isolated performance bootstrap`).

## Risks

- The bootstrap path is covered through real `AppModel`, `WorkspacePersistence`, and `SettingsStore` instances, but no interactive UI launch was performed.
- Profile missing/insecure endpoint behavior is unit-tested through the throwing resolver used by the fail-fast production convenience; deliberately triggering the production precondition would terminate the test process.
- Existing build warnings were not changed because they are outside A1 scope.
