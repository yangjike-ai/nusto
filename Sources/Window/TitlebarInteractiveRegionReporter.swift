// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import AppKit
import SwiftUI

/// Reports a SwiftUI view's laid-out frame in window coordinates. Consumed
/// by two MainWindowController behaviors:
/// - the titlebar double-click fallback, which must not consume clicks
///   inside that view;
/// - `NustoWindow.performDrag(with:)`, which must not move the window when
///   a drag starts inside that view (the tab strip lives in the titlebar
///   drag region, and its cells have their own drag-reorder gesture).
///
/// Attach this to the single top interaction strip (tabs and their controls):
/// `.reportsTitlebarInteractiveRegion()`. `widthCap` optionally narrows the
/// reported rect to the view's leading edge — used to cover only the actual
/// tabs + "+" button so the strip's empty trailing area keeps dragging the
/// window (and accepts titlebar double-clicks).
struct TitlebarInteractiveRegionReporter: NSViewRepresentable {
    var widthCap: CGFloat? = nil

    func makeNSView(context: Context) -> ReportingView {
        ReportingView(widthCap: widthCap)
    }

    func updateNSView(_ view: ReportingView, context: Context) {
        view.widthCap = widthCap
        view.publishFrame()
    }

    static func dismantleNSView(
        _ view: ReportingView,
        coordinator: Void
    ) {
        view.stopReporting()
    }

    final class ReportingView: NSView {
        var widthCap: CGFloat?
        private weak var reportedWindow: NSWindow?

        init(widthCap: CGFloat?) {
            self.widthCap = widthCap
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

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
            var rect = bounds
            if let widthCap {
                rect.size.width = min(rect.width, widthCap)
            }
            MainWindowController.publishTitlebarInteractiveFrames(
                [convert(rect, to: nil)],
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
    func reportsTitlebarInteractiveRegion(
        isEnabled: Bool = true,
        widthCap: CGFloat? = nil
    ) -> some View {
        if isEnabled {
            background(
                TitlebarInteractiveRegionReporter(widthCap: widthCap)
                    .allowsHitTesting(false)
            )
        } else {
            self
        }
    }
}
