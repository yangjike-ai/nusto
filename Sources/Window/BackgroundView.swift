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

import SwiftUI
import AppKit
import CoreImage

struct BackgroundView: NSViewRepresentable {
    let opacity: Double
    let blurRadius: Int

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.alphaValue = max(0, min(1, opacity))
        nsView.layer?.backgroundColor = NSColor.black.withAlphaComponent(1.0 - opacity).cgColor
        if blurRadius > 0 {
            let filter = CIFilter(name: "CIGaussianBlur")
            filter?.setValue(Double(blurRadius), forKey: "inputRadius")
            nsView.layer?.backgroundFilters = filter.map { [$0] } ?? []
        } else {
            nsView.layer?.backgroundFilters = []
        }
    }
}
