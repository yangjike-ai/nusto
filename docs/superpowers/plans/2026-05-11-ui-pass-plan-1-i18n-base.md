# UI Pass — Plan 1: i18n Base Build

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add `Localizable.xcstrings` catalog, the `languageOverride` setting, and a Settings → General → Language section, so future plans (2-6) can write all new user-visible strings through `String(localized:)` from day one.

**Architecture:** Use Xcode 15+ string catalog (`.xcstrings`). At launch, if `languageOverride != "system"`, set `AppleLanguages` UserDefault before any UI loads. Override changes prompt the user to restart nusto. No string sweep of existing code in this plan — only the catalog scaffolding plus the override mechanism. Sweep happens incrementally as plans 2-6 touch each surface.

**Tech Stack:** Swift 5.10 + SwiftUI/AppKit, Xcode 15 string catalog, `String(localized:)`, `Bundle`, `UserDefaults`.

**Spec:** `docs/superpowers/specs/2026-05-11-pane-ux-and-platform-pass-design.md` (§C)

---

## Verification commands (used throughout)

| Purpose | Command |
| --- | --- |
| Regenerate xcodeproj after add/remove/move files | `cd /Users/quying/work/gitlab/nusto && xcodegen generate` |
| Build the app | `xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 \| tail -30` |
| Run tests | `xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test 2>&1 \| tail -40` |
| Run a single test class | `xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/<TestClass> test 2>&1 \| tail -30` |

Build success ends with `** BUILD SUCCEEDED **`. Test success ends with `** TEST SUCCEEDED **`.

---

## Task 1: Create the empty `Localizable.xcstrings` catalog

**Files:**
- Create: `Resources/Localizable.xcstrings`
- Modify: `project.yml` (add the resource so xcodegen wires it into the bundle)

- [ ] **Step 1: Create the empty catalog file**

`Localizable.xcstrings` is JSON. Create the minimal valid shell with English as the source language, plus an empty `strings` map:

```json
{
  "sourceLanguage" : "en",
  "strings" : { },
  "version" : "1.0"
}
```

Write this to `Resources/Localizable.xcstrings`.

- [ ] **Step 2: Add Resources path to `project.yml`**

Read `project.yml` first to find the `targets.nusto.sources:` (and possibly `resources:`) block. Add:

```yaml
      - path: Resources
```

under the `nusto` target's `sources:` (xcodegen treats it as a resource bundle by default for `.xcstrings`/`.xcassets` types).

- [ ] **Step 3: Regenerate xcodeproj**

```bash
cd /Users/quying/work/gitlab/nusto && xcodegen generate
```

Expected last line: `Created project at /Users/quying/work/gitlab/nusto/nusto.xcodeproj`.

- [ ] **Step 4: Build to confirm Xcode picks up the catalog**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -10
```

Expected: `** BUILD SUCCEEDED **`. The `.xcstrings` file is processed by `XCStringsToolPhase` automatically when xcodegen detects the extension.

- [ ] **Step 5: Commit**

```bash
cd /Users/quying/work/gitlab/nusto
git add Resources/Localizable.xcstrings project.yml nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
i18n: add empty Localizable.xcstrings catalog

Foundation for the upcoming i18n sweep. New user-visible strings in
plans 2-6 will be added through this catalog via String(localized:).

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 2: Add `languageOverride` field to `SettingsModel.General`

**Files:**
- Modify: `Sources/Settings/SettingsModel.swift`
- Test: `Tests/Settings/SettingsModelTests.swift` (create if missing; otherwise extend)

The override is one of three values: `"system"` (follow Locale), `"en"`, `"zh-Hans"`. Store as a plain `String` (not enum) so the JSON file remains stable if we add languages later.

- [ ] **Step 1: Locate `SettingsModel.General` and add the field**

Read `Sources/Settings/SettingsModel.swift`. The `General` struct lives near the top of the file. Add:

```swift
struct General: Codable, Equatable {
    // ... existing fields ...

    /// Locale override. "system" means follow `Locale.preferredLanguages`.
    /// Other values are language codes recognized by `Bundle` lookup
    /// (e.g. "en", "zh-Hans"). Persisted, takes effect after restart.
    var languageOverride: String = "system"

    enum CodingKeys: String, CodingKey {
        // ... existing keys ...
        case languageOverride
    }
}
```

If `General` already has a custom `init(from decoder:)`, add:

```swift
self.languageOverride = (try? c.decode(String.self, forKey: .languageOverride)) ?? "system"
```

so old `settings.json` files default to `"system"` without breaking decode.

- [ ] **Step 2: Write a unit test that verifies decoding old settings sets default**

Create or extend `Tests/Settings/SettingsModelTests.swift`:

```swift
import XCTest
@testable import nusto

final class SettingsModelGeneralLanguageTests: XCTestCase {
    func test_decode_legacyJSON_withoutLanguageOverride_defaultsToSystem() throws {
        let legacy = """
        { "general": { "openOnLaunch": true } }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(SettingsModel.self, from: legacy)
        XCTAssertEqual(decoded.general.languageOverride, "system")
    }

    func test_decode_persistsLanguageOverride() throws {
        let json = """
        { "general": { "languageOverride": "zh-Hans" } }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(SettingsModel.self, from: json)
        XCTAssertEqual(decoded.general.languageOverride, "zh-Hans")
    }
}
```

Replace `"openOnLaunch": true` with whatever fields the `General` struct actually requires (read the model first; it may have other required fields with no defaults).

- [ ] **Step 3: Run the test, expect failure**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/SettingsModelGeneralLanguageTests test 2>&1 | tail -20
```

If `SettingsModelGeneralLanguageTests` doesn't exist yet (xcodegen hasn't picked it up), regenerate first. If `nustoTests` is the wrong target name, look at `project.yml` to find the actual test target name.

Expected: failure because the field/decoder doesn't exist yet.

- [ ] **Step 4: Re-run after Step 1's edit**

After Step 1's edits, the test should pass:

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/SettingsModelGeneralLanguageTests test 2>&1 | tail -10
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Settings/SettingsModel.swift Tests/Settings/SettingsModelTests.swift
git commit -m "$(cat <<'EOF'
i18n: add SettingsModel.General.languageOverride

String field, default "system", with custom decode to keep old
settings.json files working unchanged.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 3: Apply the override at app launch

**Files:**
- Modify: `Sources/App/AppDelegate.swift` (or wherever app launch runs first)

Setting `AppleLanguages` UserDefault before any view loads makes `Bundle` resolve string-catalog lookups in the chosen language. Setting it after views are built has no effect until restart, which is exactly the user-visible behavior we want anyway.

- [ ] **Step 1: Find AppDelegate's earliest hook and add the override**

Read `Sources/App/AppDelegate.swift` (or `NustoApp.swift` if no separate AppDelegate). Locate `applicationWillFinishLaunching` or similar. Add at the top (before any other work that might read locale):

```swift
private func applyLanguageOverrideIfNeeded() {
    let settings = SettingsStore.shared.load() // or however settings are loaded at startup
    let override = settings.general.languageOverride
    guard override != "system" else { return }
    UserDefaults.standard.set([override], forKey: "AppleLanguages")
    UserDefaults.standard.synchronize()
}

func applicationWillFinishLaunching(_ notification: Notification) {
    applyLanguageOverrideIfNeeded()
    // ... rest of existing launch code ...
}
```

If `SettingsStore.shared.load()` isn't the right call, follow the chain from how `AppModel` reads settings today and use the same path. The settings load must happen before this call.

If there's no `applicationWillFinishLaunching`, use `applicationDidFinishLaunching` and add the override at the very top — Bundle lookups happen lazily, so even setting it inside `didFinishLaunching` works as long as no localized string was already accessed.

- [ ] **Step 2: Build to verify it compiles**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -10
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 3: Manual verify with a smoke string**

Add a temporary smoke entry to `Resources/Localizable.xcstrings`:

```json
{
  "sourceLanguage" : "en",
  "strings" : {
    "i18n.smoke" : {
      "localizations" : {
        "en" : { "stringUnit" : { "state" : "translated", "value" : "ENG" } },
        "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "中" } }
      }
    }
  },
  "version" : "1.0"
}
```

In any always-rendered view (e.g. `SettingsRoot`'s top label as a temporary log), add:

```swift
print("[i18n smoke]", String(localized: "i18n.smoke"))
```

Manually edit `~/Library/Application Support/<bundle-id>/settings.json` to set `general.languageOverride = "zh-Hans"`, restart nusto, observe the console prints `中`. Set back to `"en"`, restart, prints `ENG`.

After verifying, **revert the smoke print and remove the smoke key**. Commit cleanup as part of Step 4.

- [ ] **Step 4: Commit**

```bash
git add Sources/App/AppDelegate.swift Resources/Localizable.xcstrings
git commit -m "$(cat <<'EOF'
i18n: apply languageOverride at app launch

Before any UI loads, set AppleLanguages UserDefault from
settings.general.languageOverride so string-catalog lookups resolve
to the chosen language.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 4: Add Settings → General → Language section UI

**Files:**
- Modify: `Sources/Settings/UI/GeneralPane.swift`
- Add three string-catalog entries in `Resources/Localizable.xcstrings`

Layout: a `SettingsSection(label: "Language")` containing a `SettingsRowCard` with a Picker bound to `settings.general.languageOverride`. When the binding changes to a value different from the loaded value, surface a "Restart nusto" inline button.

- [ ] **Step 1: Add three string entries to the catalog**

Edit `Resources/Localizable.xcstrings`:

```json
{
  "sourceLanguage" : "en",
  "strings" : {
    "settings.general.language.section" : {
      "localizations" : {
        "en" : { "stringUnit" : { "state" : "translated", "value" : "Language" } },
        "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "语言" } }
      }
    },
    "settings.general.language.label" : {
      "localizations" : {
        "en" : { "stringUnit" : { "state" : "translated", "value" : "Display language" } },
        "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "显示语言" } }
      }
    },
    "settings.general.language.option.system" : {
      "localizations" : {
        "en" : { "stringUnit" : { "state" : "translated", "value" : "Follow system" } },
        "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "跟随系统" } }
      }
    },
    "settings.general.language.option.en" : {
      "localizations" : {
        "en" : { "stringUnit" : { "state" : "translated", "value" : "English" } },
        "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "English" } }
      }
    },
    "settings.general.language.option.zhHans" : {
      "localizations" : {
        "en" : { "stringUnit" : { "state" : "translated", "value" : "简体中文" } },
        "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "简体中文" } }
      }
    },
    "settings.general.language.restartHint" : {
      "localizations" : {
        "en" : { "stringUnit" : { "state" : "translated", "value" : "Restart nusto to apply." } },
        "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "重启 nusto 以生效。" } }
      }
    },
    "settings.general.language.restartButton" : {
      "localizations" : {
        "en" : { "stringUnit" : { "state" : "translated", "value" : "Restart now" } },
        "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "立即重启" } }
      }
    }
  },
  "version" : "1.0"
}
```

- [ ] **Step 2: Add the Language section to GeneralPane**

Edit `Sources/Settings/UI/GeneralPane.swift`. After existing sections, add:

```swift
struct GeneralPane: View {
    @EnvironmentObject var appModel: AppModel
    @State private var loadedOverride: String = "system"
    @State private var pendingOverride: String = "system"

    var body: some View {
        SettingsPaneShell(title: "General") {
            // ... existing sections ...

            SettingsSection(label: String(localized: "settings.general.language.section")) {
                SettingsRowCard(label: String(localized: "settings.general.language.label")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("", selection: $pendingOverride) {
                            Text(String(localized: "settings.general.language.option.system")).tag("system")
                            Text(String(localized: "settings.general.language.option.en")).tag("en")
                            Text(String(localized: "settings.general.language.option.zhHans")).tag("zh-Hans")
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .onChange(of: pendingOverride) { newValue in
                            appModel.settings.general.languageOverride = newValue
                            try? appModel.persist()
                        }

                        if pendingOverride != loadedOverride {
                            HStack(spacing: 8) {
                                Text(String(localized: "settings.general.language.restartHint"))
                                    .font(Typography.tag)
                                    .foregroundColor(Palette.subtleText)
                                Button(String(localized: "settings.general.language.restartButton")) {
                                    relaunchApp()
                                }
                                .buttonStyle(.borderless)
                                .foregroundColor(Palette.cyan)
                                .font(Typography.tag)
                                .tracking(LetterSpacing.tag)
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            loadedOverride = appModel.settings.general.languageOverride
            pendingOverride = loadedOverride
        }
    }

    private func relaunchApp() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.launchPath = "/usr/bin/open"
        task.arguments = ["-n", path]
        try? task.run()
        NSApp.terminate(nil)
    }
}
```

- [ ] **Step 3: Add the Language row to `SettingsCatalog.rows` for searchability**

Edit `Sources/Settings/UI/SettingsRoot.swift`'s `SettingsCatalog.rows` array. Add:

```swift
.init(id: "general.language",
      label: "Display language",
      keywords: ["language", "locale", "english", "chinese", "zh", "中文", "语言"],
      pane: .general),
```

The `label` here is the search-result text shown in the sidebar. Keep it English; the search itself is case-insensitive. Bilingual `keywords` let zh-Hans users find it by typing "语言".

- [ ] **Step 4: Build and run, manual verify**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -10
```

Then launch nusto, open Settings → General. Verify:

- New "Language" section appears at the bottom.
- Picker shows three options: Follow system / English / 简体中文.
- Selecting a different option shows the restart hint + button.
- Clicking "Restart now" relaunches nusto.
- After relaunch, the Language picker reflects the persisted override and the rest of the UI is in the chosen language (will only show effects when other plans land their string sweeps; for now just verify no crash and the picker still works).

- [ ] **Step 5: Commit**

```bash
git add Sources/Settings/UI/GeneralPane.swift Sources/Settings/UI/SettingsRoot.swift Resources/Localizable.xcstrings
git commit -m "$(cat <<'EOF'
i18n: add Language section to Settings → General

Picker bound to settings.general.languageOverride with three options
(system / English / 简体中文). Restart hint + button when the user
selects a value different from the loaded one. Searchable via
SettingsCatalog with bilingual keywords.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 5: Lock convention into the codebase

**Files:**
- Create: `docs/i18n.md` (one-page convention reference for plans 2-6)

This is documentation, not code. Plans 2-6 will write `String(localized:)` for any new user-visible string they introduce, and add corresponding catalog entries. Without a written rule, future PRs will drift back to hardcoded strings.

- [ ] **Step 1: Write the convention doc**

Create `docs/i18n.md`:

```markdown
# i18n Convention

Locked rules for adding user-visible strings.

## Rule 1: Always use `String(localized:)`

```swift
// WRONG
Text("Close pane")

// RIGHT
Text(String(localized: "pane.close.menuItem"))
```

## Rule 2: Catalog entry per key

Every new key must be added to `Resources/Localizable.xcstrings` with **both**
`en` and `zh-Hans` translations before merge. Xcode opens the catalog as
a table — no manual JSON edits needed (but JSON edits are valid too).

## Rule 3: Key naming

`<surface>.<area>.<role>` lowercase camel:

- `pane.close.menuItem`
- `settings.general.language.section`
- `remote.popover.keepAlive.label`

## Rule 4: Don't localize

- Log messages (`print`, `os_log`, NSLog)
- Debug-only assertion strings
- Command names sent to CLIs (`/model`, `/effort`)
- Strings rendered by Ghostty (we don't control them)
- File paths, URLs, identifiers

## Rule 5: Override flow

`SettingsModel.General.languageOverride` controls the locale. Read by
`AppDelegate.applyLanguageOverrideIfNeeded()` at launch. Changes need a
restart — surface this in the UI via the existing restart hint pattern.

## Rule 6: zh-Hans review

All new strings get a native-speaker review pass before release. Mark
machine-translated strings with `state: "needs_review"` in the catalog.
```

- [ ] **Step 2: Commit**

```bash
git add docs/i18n.md
git commit -m "$(cat <<'EOF'
docs: add i18n convention reference

Captures the rules upcoming plans 2-6 must follow when adding any
user-visible string.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Self-review checklist for plan 1

- Catalog file exists and builds → Task 1 ✓
- Setting field persists across launches → Task 2 ✓
- Override applied before UI loads → Task 3 ✓
- User-visible toggle in Settings → Task 4 ✓
- Convention written down for future plans → Task 5 ✓

Plan 1 is the unblock for all subsequent plans. Plans 2-6 should add their
strings to the catalog as they go, never hardcoded.
