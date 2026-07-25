// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import AppKit
import SwiftUI

/// Reports a SwiftUI view's laid-out frame in window coordinates so the
/// titlebar double-click fallback does not consume clicks inside that view.
///
/// Attach this to the single top interaction strip (tabs and their controls):
/// `.reportsTitlebarInteractiveRegion()`.
struct TitlebarInteractiveRegionReporter: NSViewRepresentable {
    func makeNSView(context: Context) -> ReportingView {
        ReportingView()
    }

    func updateNSView(_ view: ReportingView, context: Context) {
        view.publishFrame()
    }

    static func dismantleNSView(
        _ view: ReportingView,
        coordinator: Void
    ) {
        view.stopReporting()
    }

    final class ReportingView: NSView {
        private weak var reportedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            publishFrame()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            publishFrame()
        }

        override func setFrameOrigin(_ newOrigin: NSPoint) {
            super.setFrameOrigin(newOrigin)
            publishFrame()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            publishFrame()
        }

        func publishFrame() {
            guard let window, !bounds.isEmpty else { return }
            if let previous = reportedWindow, previous !== window {
                MainWindowController.publishTitlebarInteractiveFrames(
                    [],
                    in: previous
                )
            }
            reportedWindow = window
            MainWindowController.publishTitlebarInteractiveFrames(
                [convert(bounds, to: nil)],
                in: window
            )
        }

        func stopReporting() {
            guard let reportedWindow else { return }
            MainWindowController.publishTitlebarInteractiveFrames(
                [],
                in: reportedWindow
            )
            self.reportedWindow = nil
        }
    }
}

extension View {
    @ViewBuilder
    func reportsTitlebarInteractiveRegion(isEnabled: Bool = true) -> some View {
        if isEnabled {
            background(
                TitlebarInteractiveRegionReporter()
                    .allowsHitTesting(false)
            )
        } else {
            self
        }
    }
}
