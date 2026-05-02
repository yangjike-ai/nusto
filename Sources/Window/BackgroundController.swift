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
import Combine

@MainActor
final class BackgroundController: ObservableObject {
    @Published var windowOpacity: Double = SettingsModel.defaults.appearance.windowOpacity
    @Published var blurRadius: Int = SettingsModel.defaults.appearance.backgroundBlur
    @Published var sidebarInherits: Bool = SettingsModel.defaults.appearance.sidebarInheritsBackground

    private var cancellables: Set<AnyCancellable> = []

    init(settings: SettingsModel) {
        applySettings(settings.appearance)
    }

    func applySettings(_ a: SettingsModel.Appearance) {
        windowOpacity = a.windowOpacity
        blurRadius = a.backgroundBlur
        sidebarInherits = a.sidebarInheritsBackground
    }

    var sidebarOpacity: Double { sidebarInherits ? windowOpacity : 0.5 }
    var sidebarBlur: Int { sidebarInherits ? blurRadius : 14 }
}
