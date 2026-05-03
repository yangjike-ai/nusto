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
final class SidebarController: ObservableObject {
    enum State: Equatable {
        case collapsed
        case expanded
    }

    static let expandedWidth: CGFloat = 240
    static let pinPersistKey = "nusto.sidebar.isPinned"

    @Published private(set) var state: State = .collapsed
    @Published private(set) var isPinned: Bool

    private let hoverDelay: Duration
    private var hoverTask: Task<Void, Never>?

    init(hoverDelay: Duration = .milliseconds(150)) {
        self.hoverDelay = hoverDelay
        let pinned = UserDefaults.standard.bool(forKey: Self.pinPersistKey)
        self.isPinned = pinned
        self.state = pinned ? .expanded : .collapsed
    }

    /// Inline width occupied in the layout.
    /// - Pinned: full sidebar width, pushes main content to the right.
    /// - Unpinned: 0, sidebar (when visible) floats over main content.
    var targetWidth: CGFloat {
        isPinned ? Self.expandedWidth : 0
    }

    /// True when sidebar should be drawn as an overlay panel sliding in from the left.
    var isOverlayVisible: Bool {
        !isPinned && state == .expanded
    }

    func hoverEntered() {
        guard !isPinned else { return }
        hoverTask?.cancel()
        hoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.hoverDelay ?? .milliseconds(200))
            if Task.isCancelled { return }
            self?.state = .expanded
        }
    }

    func hoverExited() {
        guard !isPinned else { return }
        hoverTask?.cancel()
        state = .collapsed
    }

    func togglePin() {
        isPinned.toggle()
        UserDefaults.standard.set(isPinned, forKey: Self.pinPersistKey)
        state = isPinned ? .expanded : .collapsed
    }
}
