// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import XCTest
@testable import Nusto

final class SettingsModelTests: XCTestCase {
    func testDefaultSettings_hasReasonableValues() {
        let s = SettingsModel.defaults
        XCTAssertEqual(s.appearance.windowOpacity, 0.70, accuracy: 0.001)
        XCTAssertEqual(s.appearance.backgroundBlur, 80)
        XCTAssertFalse(s.appearance.reduceMotion)
    }

    func testSettings_codableRoundTrip() throws {
        var s = SettingsModel.defaults
        s.appearance.windowOpacity = 0.8
        s.appearance.backgroundBlur = 60
        let data = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(SettingsModel.self, from: data)
        XCTAssertEqual(decoded.appearance.windowOpacity, 0.8, accuracy: 0.001)
        XCTAssertEqual(decoded.appearance.backgroundBlur, 60)
    }

    func testWindowOpacity_clampsToMinAnd1() {
        var s = SettingsModel.defaults
        s.appearance.windowOpacity = 1.5
        XCTAssertEqual(s.appearance.windowOpacity, 1.0, accuracy: 0.001)
        // Below the configured floor — clamps up, not to 0.
        s.appearance.windowOpacity = 0.1
        XCTAssertEqual(
            s.appearance.windowOpacity,
            SettingsModel.Appearance.minWindowOpacity,
            accuracy: 0.001
        )
    }

    func testBackgroundBlur_clampsToMinAnd80() {
        var s = SettingsModel.defaults
        s.appearance.backgroundBlur = 100
        XCTAssertEqual(s.appearance.backgroundBlur, 80)
        // Below the configured floor — clamps up, not to 0.
        s.appearance.backgroundBlur = 10
        XCTAssertEqual(s.appearance.backgroundBlur, SettingsModel.Appearance.minBackgroundBlur)
    }

    func testSettings_decodesOlderFileWithSidebarInheritsBackground() throws {
        let json = """
        {
          "appearance" : {
            "backgroundBlur" : 20,
            "reduceMotion" : false,
            "sidebarInheritsBackground" : true,
            "windowOpacity" : 0.78
          },
          "atlas" : {
            "customPathExtensions" : ["md", "markdown"],
            "customPaths" : [],
            "enabledSources" : {},
            "rememberedWorkspaceCwds" : []
          },
          "remote" : {
            "enabled" : false,
            "show" : false,
            "serverBaseURL" : "http://localhost:3000",
            "deviceLabel" : "Test Mac",
            "macDeviceId" : null,
            "macAccessToken" : null
          },
          "quota" : {
            "showInTitlebar" : true
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(SettingsModel.self, from: json)
        XCTAssertEqual(decoded.appearance.windowOpacity, 0.78, accuracy: 0.001)
        // Persisted blur below the current floor gets clamped up on load.
        XCTAssertEqual(decoded.appearance.backgroundBlur, SettingsModel.Appearance.minBackgroundBlur)
    }

    func testDefaultSettings_hasRemoteDisabled() {
        let s = SettingsModel.defaults
        XCTAssertFalse(s.remote.enabled)
        XCTAssertFalse(s.remote.deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertNil(s.remote.macDeviceId)
        XCTAssertNil(s.remote.macAccessToken)
    }

    func testDefaultSettings_showQuotaInTitlebar() {
        let s = SettingsModel.defaults
        XCTAssertTrue(s.quota.showInTitlebar)
        XCTAssertTrue(s.quota.showGrok)
        XCTAssertFalse(s.quota.trackGrokStatus)
        XCTAssertFalse(s.quota.readGrokAccountUsage)
        XCTAssertNil(s.quota.grokHomeOverride)
    }

    func testSettings_decodesOlderFileWithoutRemote() throws {
        let json = """
        {
          "appearance" : {
            "backgroundBlur" : 20,
            "reduceMotion" : false,
            "windowOpacity" : 0.78
          },
          "atlas" : {
            "customPathExtensions" : ["md", "markdown"],
            "customPaths" : [],
            "enabledSources" : {},
            "rememberedWorkspaceCwds" : []
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(SettingsModel.self, from: json)
        XCTAssertEqual(decoded.remote, .defaults)
    }

    func testRemoteSettings_roundTrip() throws {
        var s = SettingsModel.defaults
        s.remote.enabled = true
        s.remote.useDebugServer = true
        s.remote.deviceLabel = "Quying MacBook Pro"
        s.remote.macDeviceId = "mac_123"
        s.remote.macAccessToken = "nusto_mac_secret"

        let data = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(SettingsModel.self, from: data)

        XCTAssertEqual(decoded.remote.enabled, true)
        XCTAssertEqual(decoded.remote.useDebugServer, true)
        XCTAssertEqual(decoded.remote.deviceLabel, "Quying MacBook Pro")
        XCTAssertEqual(decoded.remote.macDeviceId, "mac_123")
        XCTAssertEqual(decoded.remote.macAccessToken, "nusto_mac_secret")
    }

    func testRemoteRegistrationRequiresBothDeviceIDAndAccessToken() {
        var remote = SettingsModel.Remote.defaults
        XCTAssertFalse(remote.isRegistered)

        remote.macAccessToken = "token"
        XCTAssertFalse(remote.isRegistered)

        remote.macAccessToken = nil
        remote.macDeviceId = "mac_1"
        XCTAssertFalse(remote.isRegistered)

        remote.macAccessToken = "token"
        XCTAssertTrue(remote.isRegistered)
    }

    func test_decode_legacyRemote_withoutKeepAlive_defaultsToTrue() throws {
        // settings.json from before keepAlive existed must default to true so
        // existing users get auto-reconnect on upgrade without re-saving.
        let legacy = """
        {
          "appearance" : {
            "backgroundBlur" : 20,
            "reduceMotion" : false,
            "windowOpacity" : 0.78
          },
          "remote" : {
            "enabled" : true,
            "show" : true,
            "useDebugServer" : false,
            "deviceLabel" : "MyMac",
            "macDeviceId" : "abc",
            "macAccessToken" : "tok"
          }
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(SettingsModel.self, from: legacy)
        XCTAssertTrue(decoded.remote.keepAlive)
    }

    func testRemoteSettings_decodesLegacyServerBaseURLAsNoOp() throws {
        // Old settings.json with serverBaseURL — must decode without throwing,
        // and the legacy field is silently ignored.
        let legacyJSON = """
        {
            "enabled": false,
            "show": false,
            "serverBaseURL": "https://old.example.com",
            "deviceLabel": "Test Mac",
            "macDeviceId": null,
            "macAccessToken": null
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(SettingsModel.Remote.self, from: legacyJSON)
        XCTAssertEqual(decoded.deviceLabel, "Test Mac")
        XCTAssertEqual(decoded.useDebugServer, false)
        XCTAssertEqual(decoded.enabled, false)
    }

    func testQuotaSettings_roundTrip() throws {
        var s = SettingsModel.defaults
        s.quota.showInTitlebar = false

        let data = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(SettingsModel.self, from: data)

        XCTAssertFalse(decoded.quota.showInTitlebar)
    }

    func testQuotaProviderToggles_roundTrip() throws {
        var s = SettingsModel.defaults
        s.quota.showCodex = false
        s.quota.showKimi = false
        s.quota.showGrok = false
        s.quota.trackGrokStatus = true
        s.quota.readGrokAccountUsage = true
        s.quota.grokHomeOverride = "/Users/test/.config/grok"

        let data = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(SettingsModel.self, from: data)

        XCTAssertTrue(decoded.quota.showClaude)
        XCTAssertFalse(decoded.quota.showCodex)
        XCTAssertFalse(decoded.quota.showKimi)
        XCTAssertFalse(decoded.quota.showGrok)
        XCTAssertTrue(decoded.quota.trackGrokStatus)
        XCTAssertTrue(decoded.quota.readGrokAccountUsage)
        XCTAssertEqual(decoded.quota.grokHomeOverride, "/Users/test/.config/grok")
    }

    func test_decode_legacyQuota_withoutProviderKeys_defaultsToAllVisible() throws {
        // settings.json from before the per-provider toggles existed must
        // default every provider to visible so the bar doesn't empty on upgrade.
        let legacy = """
        {
          "appearance" : {
            "backgroundBlur" : 20,
            "reduceMotion" : false,
            "windowOpacity" : 0.78
          },
          "quota" : {
            "showInTitlebar" : false
          }
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(SettingsModel.self, from: legacy)
        XCTAssertFalse(decoded.quota.showInTitlebar)
        XCTAssertTrue(decoded.quota.showClaude)
        XCTAssertTrue(decoded.quota.showCodex)
        XCTAssertTrue(decoded.quota.showKimi)
        XCTAssertTrue(decoded.quota.showGrok)
        XCTAssertFalse(decoded.quota.trackGrokStatus)
        XCTAssertFalse(decoded.quota.readGrokAccountUsage)
        XCTAssertNil(decoded.quota.grokHomeOverride)
    }

    // MARK: - General (language override)

    func testDefaultSettings_generalDefaultsToSystemLanguage() {
        XCTAssertEqual(SettingsModel.defaults.general.languageOverride, "system")
        XCTAssertFalse(SettingsModel.defaults.general.acceptBetaUpdates)
        XCTAssertFalse(SettingsModel.defaults.general.showPaneFooterBar)
    }

    func testGeneralAcceptBetaUpdates_roundTrip() throws {
        var s = SettingsModel.defaults
        s.general.acceptBetaUpdates = true
        let data = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(SettingsModel.self, from: data)
        XCTAssertTrue(decoded.general.acceptBetaUpdates)
    }

    func testGeneralShowPaneFooterBar_roundTrip() throws {
        var s = SettingsModel.defaults
        s.general.showPaneFooterBar = true
        let data = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(SettingsModel.self, from: data)
        XCTAssertTrue(decoded.general.showPaneFooterBar)
    }

    func testSettings_decodesGeneralBlockWithoutAcceptBetaUpdatesAsFalse() throws {
        // `general` block from before the beta toggle existed — must decode
        // with the toggle off instead of resetting the block.
        let json = """
        {
          "appearance" : {
            "backgroundBlur" : 20,
            "reduceMotion" : false,
            "windowOpacity" : 0.78
          },
          "general" : {
            "languageOverride" : "zh-Hans"
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(SettingsModel.self, from: json)
        XCTAssertEqual(decoded.general.languageOverride, "zh-Hans")
        XCTAssertFalse(decoded.general.acceptBetaUpdates)
        XCTAssertFalse(decoded.general.showPaneFooterBar)
    }

    func testGeneralLanguage_roundTrip() throws {
        var s = SettingsModel.defaults
        s.general.languageOverride = "zh-Hans"
        let data = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(SettingsModel.self, from: data)
        XCTAssertEqual(decoded.general.languageOverride, "zh-Hans")
    }

    func testSettings_decodesLegacyFileWithoutGeneralBlock() throws {
        // Legacy settings.json predates the `general` block entirely.
        // Must decode without throwing and default `general` to defaults.
        let json = """
        {
          "appearance" : {
            "backgroundBlur" : 20,
            "reduceMotion" : false,
            "windowOpacity" : 0.78
          },
          "atlas" : {
            "customPathExtensions" : ["md", "markdown"],
            "customPaths" : [],
            "enabledSources" : {},
            "rememberedWorkspaceCwds" : []
          },
          "remote" : {
            "enabled" : false,
            "show" : false,
            "useDebugServer" : false,
            "deviceLabel" : "Test Mac",
            "macDeviceId" : null,
            "macAccessToken" : null
          },
          "quota" : {
            "showInTitlebar" : true
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(SettingsModel.self, from: json)
        XCTAssertEqual(decoded.general.languageOverride, "system")
        XCTAssertFalse(decoded.general.showPaneFooterBar)
    }

    func testSettings_decodesPersistedLanguageOverride() throws {
        let json = """
        {
          "appearance" : {
            "backgroundBlur" : 20,
            "reduceMotion" : false,
            "windowOpacity" : 0.78
          },
          "atlas" : {
            "customPathExtensions" : ["md", "markdown"],
            "customPaths" : [],
            "enabledSources" : {},
            "rememberedWorkspaceCwds" : []
          },
          "remote" : {
            "enabled" : false,
            "show" : false,
            "useDebugServer" : false,
            "deviceLabel" : "Test Mac",
            "macDeviceId" : null,
            "macAccessToken" : null
          },
          "quota" : {
            "showInTitlebar" : true
          },
          "general" : {
            "languageOverride" : "zh-Hans"
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(SettingsModel.self, from: json)
        XCTAssertEqual(decoded.general.languageOverride, "zh-Hans")
    }

    func testSettings_decodesGeneralBlockWithoutLanguageOverrideAsDefault() throws {
        // `general` block present but missing the field — defaults to system.
        let json = """
        {
          "appearance" : {
            "backgroundBlur" : 20,
            "reduceMotion" : false,
            "windowOpacity" : 0.78
          },
          "atlas" : {
            "customPathExtensions" : ["md", "markdown"],
            "customPaths" : [],
            "enabledSources" : {},
            "rememberedWorkspaceCwds" : []
          },
          "remote" : {
            "enabled" : false,
            "show" : false,
            "useDebugServer" : false,
            "deviceLabel" : "Test Mac",
            "macDeviceId" : null,
            "macAccessToken" : null
          },
          "quota" : {
            "showInTitlebar" : true
          },
          "general" : { }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(SettingsModel.self, from: json)
        XCTAssertEqual(decoded.general.languageOverride, "system")
    }

    func testSettings_decodesOlderFileWithoutQuota() throws {
        let json = """
        {
          "appearance" : {
            "backgroundBlur" : 20,
            "reduceMotion" : false,
            "windowOpacity" : 0.78
          },
          "atlas" : {
            "customPathExtensions" : ["md", "markdown"],
            "customPaths" : [],
            "enabledSources" : {},
            "rememberedWorkspaceCwds" : []
          },
          "remote" : {
            "enabled" : false,
            "serverBaseURL" : "http://localhost:3000",
            "deviceLabel" : "Test Mac",
            "macDeviceId" : null,
            "macAccessToken" : null
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(SettingsModel.self, from: json)
        XCTAssertTrue(decoded.quota.showInTitlebar)
    }
}
