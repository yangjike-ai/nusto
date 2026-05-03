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
    private let hoverExitDelay: Duration
    private var hoverTask: Task<Void, Never>?

    init(hoverDelay: Duration = .milliseconds(150),
         hoverExitDelay: Duration = .milliseconds(140)) {
        self.hoverDelay = hoverDelay
        self.hoverExitDelay = hoverExitDelay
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
        // Cancelling here is what stops a pending collapse from firing while
        // the cursor briefly leaves and returns (e.g. mid transition animation).
        hoverTask?.cancel()
        if state == .expanded { return }
        hoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.hoverDelay ?? .milliseconds(150))
            if Task.isCancelled { return }
            self?.state = .expanded
        }
    }

    func hoverExited() {
        guard !isPinned else { return }
        hoverTask?.cancel()
        if state == .collapsed { return }
        // Defer the actual collapse so a quick re-enter (e.g. hit-test flapping
        // during the slide-in transition) can cancel it before it fires.
        hoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.hoverExitDelay ?? .milliseconds(140))
            if Task.isCancelled { return }
            self?.state = .collapsed
        }
    }

    func togglePin() {
        isPinned.toggle()
        UserDefaults.standard.set(isPinned, forKey: Self.pinPersistKey)
        state = isPinned ? .expanded : .collapsed
    }
}
