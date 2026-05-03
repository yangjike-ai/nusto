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
import GhosttyKit

/// Maps a `ghostty_surface_t` (opaque C pointer) → its Swift `TerminalSurface`
/// wrapper. Lets the global C action / clipboard callbacks find the right
/// Swift object when ghostty calls back into us with only a surface handle.
@MainActor
final class TerminalSurfaceRegistry {
    static let shared = TerminalSurfaceRegistry()

    private var surfaces: [UnsafeMutableRawPointer: TerminalSurface] = [:]

    private init() {}

    func register(_ surface: TerminalSurface, for handle: ghostty_surface_t) {
        surfaces[handle] = surface
    }

    func unregister(_ handle: ghostty_surface_t) {
        surfaces.removeValue(forKey: handle)
    }

    func surface(for handle: ghostty_surface_t) -> TerminalSurface? {
        surfaces[handle]
    }
}
