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

import Foundation

struct SettingsModel: Codable, Equatable {
    var appearance: Appearance
    var atlas: AtlasScope
    var remote: Remote
    var quota: Quota
    var general: General

    static let defaults = SettingsModel(
        appearance: .defaults,
        atlas: .defaults,
        remote: .defaults,
        quota: .defaults,
        general: .defaults
    )

    init(
        appearance: Appearance,
        atlas: AtlasScope = .defaults,
        remote: Remote = .defaults,
        quota: Quota = .defaults,
        general: General = .defaults
    ) {
        self.appearance = appearance
        self.atlas = atlas
        self.remote = remote
        self.quota = quota
        self.general = general
    }

    /// Tolerate older settings files (no `atlas` / `general` key) by filling defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.appearance = try c.decode(Appearance.self, forKey: .appearance)
        self.atlas = (try? c.decode(AtlasScope.self, forKey: .atlas)) ?? .defaults
        self.remote = (try? c.decode(Remote.self, forKey: .remote)) ?? .defaults
        self.quota = (try? c.decode(Quota.self, forKey: .quota)) ?? .defaults
        self.general = (try? c.decode(General.self, forKey: .general)) ?? .defaults
    }

    enum CodingKeys: String, CodingKey { case appearance, atlas, remote, quota, general }

    /// App-wide preferences that don't fit into the topic-specific structs
    /// above. Currently holds the language override; future single-knob
    /// settings (e.g. "open at login") would go here too.
    struct General: Codable, Equatable {
        /// Locale override. `"system"` means follow `Locale.preferredLanguages`.
        /// Other values are language codes recognised by `Bundle` lookup
        /// (e.g. `"en"`, `"zh-Hans"`). Persisted; takes effect after restart.
        var languageOverride: String
        /// Opt into the beta update channel: heartbeats report
        /// `channel = "beta"` so the server can offer pre-release builds.
        var acceptBetaUpdates: Bool
        /// Show the per-pane AI status strip at the bottom of terminal panes.
        /// Defaults off so terminal panes maximize their initial content area.
        /// An explicitly persisted value still wins during decoding.
        var showPaneFooterBar: Bool

        static let defaults = General(
            languageOverride: "system",
            acceptBetaUpdates: false,
            showPaneFooterBar: false
        )

        enum CodingKeys: String, CodingKey {
            case languageOverride, acceptBetaUpdates, showPaneFooterBar
        }

        init(
            languageOverride: String = "system",
            acceptBetaUpdates: Bool = false,
            showPaneFooterBar: Bool = false
        ) {
            self.languageOverride = languageOverride
            self.acceptBetaUpdates = acceptBetaUpdates
            self.showPaneFooterBar = showPaneFooterBar
        }

        /// Custom decoder so older settings.json files (no `languageOverride`
        /// / `acceptBetaUpdates` key, or no `general` block at all) keep
        /// working without resetting.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.languageOverride =
                (try? c.decode(String.self, forKey: .languageOverride)) ?? "system"
            self.acceptBetaUpdates =
                (try? c.decode(Bool.self, forKey: .acceptBetaUpdates)) ?? false
            self.showPaneFooterBar =
                (try? c.decode(Bool.self, forKey: .showPaneFooterBar)) ?? false
        }
    }

    struct Quota: Codable, Equatable {
        var showInTitlebar: Bool
        /// Per-provider visibility toggles for the titlebar quota bar.
        /// Data loading is unaffected — these only gate rendering.
        var showClaude: Bool
        var showCodex: Bool
        var showKimi: Bool
        var showGrok: Bool
        /// Grok Build integrations are separately opt-in. Status tracking
        /// installs/reads lifecycle metadata; account usage starts a
        /// short-lived local ACP sidecar. Neither follows the display toggle.
        var trackGrokStatus: Bool
        var readGrokAccountUsage: Bool
        /// Optional absolute GROK_HOME selected by the user. `nil` keeps
        /// environment/default resolution authoritative.
        var grokHomeOverride: String?

        static let defaults = Quota(
            showInTitlebar: true,
            showClaude: true,
            showCodex: true,
            showKimi: true,
            showGrok: true,
            trackGrokStatus: false,
            readGrokAccountUsage: false,
            grokHomeOverride: nil
        )

        init(
            showInTitlebar: Bool,
            showClaude: Bool = true,
            showCodex: Bool = true,
            showKimi: Bool = true,
            showGrok: Bool = true,
            trackGrokStatus: Bool = false,
            readGrokAccountUsage: Bool = false,
            grokHomeOverride: String? = nil
        ) {
            self.showInTitlebar = showInTitlebar
            self.showClaude = showClaude
            self.showCodex = showCodex
            self.showKimi = showKimi
            self.showGrok = showGrok
            self.trackGrokStatus = trackGrokStatus
            self.readGrokAccountUsage = readGrokAccountUsage
            self.grokHomeOverride = grokHomeOverride
        }

        enum CodingKeys: String, CodingKey {
            case showInTitlebar, showClaude, showCodex, showKimi, showGrok
            case trackGrokStatus, readGrokAccountUsage, grokHomeOverride
        }

        /// Custom decoder so older settings.json files (no per-provider
        /// keys) decode with every provider visible instead of resetting
        /// the whole Quota struct to `.defaults`.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.showInTitlebar = (try? c.decode(Bool.self, forKey: .showInTitlebar)) ?? true
            self.showClaude = (try? c.decode(Bool.self, forKey: .showClaude)) ?? true
            self.showCodex = (try? c.decode(Bool.self, forKey: .showCodex)) ?? true
            self.showKimi = (try? c.decode(Bool.self, forKey: .showKimi)) ?? true
            self.showGrok = (try? c.decode(Bool.self, forKey: .showGrok)) ?? true
            self.trackGrokStatus =
                (try? c.decode(Bool.self, forKey: .trackGrokStatus)) ?? false
            self.readGrokAccountUsage =
                (try? c.decode(Bool.self, forKey: .readGrokAccountUsage)) ?? false
            self.grokHomeOverride =
                try? c.decodeIfPresent(String.self, forKey: .grokHomeOverride)
        }

        /// The bar reserves titlebar space only when at least one provider
        /// is visible — all-off collapses the reservation entirely.
        var effectiveShowInTitlebar: Bool {
            showInTitlebar && (showClaude || showCodex || showKimi || showGrok)
        }
    }

    struct Remote: Codable, Equatable {
        var enabled: Bool
        /// User preference: should the Remote icon appear in the titlebar?
        /// Independent from `enabled` — users can keep the connection running
        /// while hiding the icon, or vice versa. Auto-flips to `true` inside
        /// `RemoteController.register()` so the icon surfaces on first pair.
        var show: Bool
        /// Debug-only toggle: when true in a Debug build, the app connects to
        /// NustoDebugServerBaseURL (localhost:3000) instead of NustoServerBaseURL.
        /// Compile-time #if DEBUG gates in the UI mean Release builds have no
        /// code path that honours this field.
        var useDebugServer: Bool
        var deviceLabel: String
        var macDeviceId: String?
        var macAccessToken: String?
        /// Auto-reconnect on transient disconnects (network blips, server
        /// restarts, Mac wake). Default true; user can opt out from the
        /// popover or Settings → Remote. Server-authoritative stop signals
        /// (revoked / deviceRemoved / versionMismatch) ignore this flag.
        var keepAlive: Bool

        init(
            enabled: Bool,
            show: Bool,
            useDebugServer: Bool,
            deviceLabel: String,
            macDeviceId: String?,
            macAccessToken: String?,
            keepAlive: Bool = true
        ) {
            self.enabled = enabled
            self.show = show
            self.useDebugServer = useDebugServer
            self.deviceLabel = deviceLabel
            self.macDeviceId = macDeviceId
            self.macAccessToken = macAccessToken
            self.keepAlive = keepAlive
        }

        enum CodingKeys: String, CodingKey {
            case enabled, show, useDebugServer, deviceLabel, macDeviceId, macAccessToken, keepAlive
            // Legacy key "serverBaseURL" is not listed here; Codable ignores unknown
            // keys on decode, silently migrating old persisted data.
        }

        /// Custom decoder so older settings.json files (no `show` / `useDebugServer`
        /// keys) still keep their credentials. Without this, the parent `SettingsModel`
        /// decoder catches the failure and resets the whole Remote struct to `.defaults`,
        /// forcing users to re-register.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? false
            self.show = (try? c.decode(Bool.self, forKey: .show)) ?? false
            self.useDebugServer = (try? c.decode(Bool.self, forKey: .useDebugServer)) ?? false
            self.deviceLabel = try c.decode(String.self, forKey: .deviceLabel)
            self.macDeviceId = try c.decodeIfPresent(String.self, forKey: .macDeviceId)
            self.macAccessToken = try c.decodeIfPresent(String.self, forKey: .macAccessToken)
            self.keepAlive = (try? c.decode(Bool.self, forKey: .keepAlive)) ?? true
        }

        static var defaults: Remote {
            Remote(
                enabled: false,
                show: false,
                useDebugServer: false,
                deviceLabel: Host.current().localizedName ?? "nusto Mac",
                macDeviceId: nil,
                macAccessToken: nil,
                keepAlive: true
            )
        }

        /// A registration is usable only when both credentials are present.
        /// Keeping this rule on the model prevents Settings and the controller
        /// from drifting into different "registered" states.
        var isRegistered: Bool {
            macDeviceId?.isEmpty == false && macAccessToken?.isEmpty == false
        }
    }

    /// Memory Atlas scope: which kinds of memory to scan + extra paths.
    /// Each `MemorySource` has a default-on/off; user toggles override.
    /// Custom paths and obsidian vault paths are appended verbatim.
    struct AtlasScope: Codable, Equatable {
        var enabledSources: [String: Bool]
        var customPaths: [String]
        var obsidianVaultPath: String?
        /// Default `customPaths` file extension whitelist.
        var customPathExtensions: [String]
        /// Recently-opened workspace cwds (used to scan project-level
        /// CLAUDE.md / AGENTS.md / etc). Updated when a workspace opens
        /// — atlas itself doesn't write here.
        var rememberedWorkspaceCwds: [String]

        static let defaults = AtlasScope(
            enabledSources: Dictionary(uniqueKeysWithValues:
                MemorySource.allCases.map { ($0.rawValue, $0.defaultEnabled) }
            ),
            customPaths: [],
            obsidianVaultPath: nil,
            customPathExtensions: ["md", "markdown"],
            rememberedWorkspaceCwds: []
        )

        func isEnabled(_ src: MemorySource) -> Bool {
            enabledSources[src.rawValue] ?? src.defaultEnabled
        }
    }

    struct Appearance: Codable, Equatable {
        private var _windowOpacity: Double
        private var _backgroundBlur: Int
        var reduceMotion: Bool

        /// Lower bound on the user-controllable opacity. Anything below this
        /// produces a washed-out look on light desktops where the workspace
        /// chrome stops being legible — 65 % is the floor where the terminal
        /// + sidebar still read clearly with heavy blur applied behind.
        static let minWindowOpacity: Double = 0.65

        /// Lower bound on background blur. Pairs with `minWindowOpacity` to
        /// keep text legible on light desktops — without enough blur, sharp
        /// wallpaper details bleed through the translucent chrome.
        static let minBackgroundBlur: Int = 50

        var windowOpacity: Double {
            get { _windowOpacity }
            set { _windowOpacity = max(Self.minWindowOpacity, min(1, newValue)) }
        }

        var backgroundBlur: Int {
            get { _backgroundBlur }
            set { _backgroundBlur = max(Self.minBackgroundBlur, min(80, newValue)) }
        }

        static let defaults = Appearance(
            _windowOpacity: 0.70,
            _backgroundBlur: 80,
            reduceMotion: false
        )

        init(
            _windowOpacity: Double = 0.70,
            _backgroundBlur: Int = 80,
            reduceMotion: Bool = false
        ) {
            self._windowOpacity = max(Self.minWindowOpacity, min(1, _windowOpacity))
            self._backgroundBlur = max(Self.minBackgroundBlur, min(80, _backgroundBlur))
            self.reduceMotion = reduceMotion
        }

        enum CodingKeys: String, CodingKey {
            case windowOpacity, backgroundBlur, reduceMotion
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let opacity = try c.decode(Double.self, forKey: .windowOpacity)
            let blur = try c.decode(Int.self, forKey: .backgroundBlur)
            let reduceMo = try c.decode(Bool.self, forKey: .reduceMotion)
            self.init(
                _windowOpacity: opacity,
                _backgroundBlur: blur,
                reduceMotion: reduceMo
            )
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(windowOpacity, forKey: .windowOpacity)
            try c.encode(backgroundBlur, forKey: .backgroundBlur)
            try c.encode(reduceMotion, forKey: .reduceMotion)
        }
    }
}
