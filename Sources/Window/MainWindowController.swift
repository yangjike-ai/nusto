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

import AppKit
import Combine
import SwiftUI

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    let id: UUID
    private let appModel: AppModel
    private let bgController: BackgroundController
    private var pseudoFullscreenState = PseudoFullscreenState()
    private var titlebarInteractiveFrames: [NSRect] = []
    nonisolated(unsafe) private var titlebarInteractiveRegionObserver: NSObjectProtocol?
    // NSEvent monitor handles are non-Sendable but only touched on the main
    // thread; deinit reads this once for cleanup.
    nonisolated(unsafe) private var titlebarDoubleClickMonitor: Any?
    private var blurCancellable: AnyCancellable?

    init(appModel: AppModel, bgController: BackgroundController) {
        self.id = UUID()
        self.appModel = appModel
        let bg = bgController
        self.bgController = bg

        let window = NustoWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // Genuinely transparent window. The .white * 0.001 backgroundColor
        // (not .clear) replicates Terminal.app and Ghostty's hairline so
        // window shadows render correctly. Real frosted-glass blur of the
        // desktop is applied via WindowBackgroundBlur (private CGS API).
        window.isOpaque = false
        window.backgroundColor = NSColor.white.withAlphaComponent(0.001)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.title = "Nusto"
        // Floor on user-driven resize. ContentView's .frame(minWidth:) is
        // inert here because we set sizingOptions = [] on the hosting view
        // (intentionally, to keep SwiftUI from re-pushing intrinsic size at
        // every layout pass). Without an AppKit-level floor the user can
        // drag the window narrower than the SidebarShell's fixed width and
        // the leading edge of sidebar content gets clipped off the window.
        // 600 × 400 = pinned sidebar (≥200) + a usable pane (~380) plus
        // titlebar/tabbar/insets — tight but coherent.
        window.contentMinSize = NSSize(width: 600, height: 400)
        window.center()
        let hostingView = NSHostingView(rootView:
            WindowRootView(appModel: appModel, bgController: bg)
        )
        // Empty sizingOptions: don't push SwiftUI intrinsic size back to AppKit
        // during display cycle (avoids _postWindowNeedsUpdateConstraints crash).
        hostingView.sizingOptions = []
        hostingView.autoresizingMask = [.width, .height]
        window.contentView = hostingView

        super.init(window: window)
        // The delegate is the primary path for intercepting titlebar
        // double-click + green-button zoom (windowShouldZoom). The local
        // monitor below is a fallback — AppKit processes the titlebar
        // double-click at a level local monitors sometimes miss.
        window.delegate = self
        // Drags starting inside a reported interactive region (the tab
        // strip) must drive the control under the cursor — e.g. tab
        // reorder — instead of moving the window. Verified: AppKit starts
        // titlebar window drags via performDrag(with:) without ever
        // consulting mouseDownCanMoveWindow, so the window subclass is the
        // only choke point that works.
        window.dragExclusionFrames = { [weak self] in
            self?.titlebarInteractiveFrames ?? []
        }
        // Apply once immediately (no-op if window not yet on screen).
        WindowBackgroundBlur.apply(to: window, radius: bgController.blurRadius)
        // Re-apply whenever the user changes the slider. Match the
        // titlebarModelCancellable pattern below: hop to main inside the
        // sink rather than relying on Published's emit thread.
        blurCancellable = bgController.$blurRadius
            .removeDuplicates()
            .sink { [weak window] radius in
                DispatchQueue.main.async {
                    guard let window else { return }
                    WindowBackgroundBlur.apply(to: window, radius: radius)
                }
            }
        installTitlebarInteractiveRegionObserver()
        installTitlebarDoubleClickHandler()
    }

    // MARK: - NSWindowDelegate

    /// macOS calls this for both the green traffic-light button and a
    /// titlebar double-click (when the system preference is set to "Zoom").
    /// We hijack it to do our pseudo-fullscreen instead of the standard
    /// "make slightly bigger" zoom AppKit would otherwise perform.
    nonisolated func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
        Task { @MainActor in self.togglePseudoFullscreen() }
        return false
    }

    /// CGS apply at init time is a no-op until the window has a real
    /// windowNumber. Re-apply once the window is actually on screen.
    nonisolated func windowDidBecomeKey(_ notification: Notification) {
        Task { @MainActor in
            guard let window = self.window else { return }
            WindowBackgroundBlur.apply(to: window, radius: self.bgController.blurRadius)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let titlebarDoubleClickMonitor {
            NSEvent.removeMonitor(titlebarDoubleClickMonitor)
        }
        if let titlebarInteractiveRegionObserver {
            NotificationCenter.default.removeObserver(
                titlebarInteractiveRegionObserver
            )
        }
    }

    /// Wrapping the hosting root in a SwiftUI View struct (rather than an
    /// inline ZStack literal) is what ensures BackgroundView re-renders
    /// when BackgroundController publishes a new opacity value.
    private struct WindowRootView: View {
        let appModel: AppModel
        @ObservedObject var bgController: BackgroundController

        init(appModel: AppModel, bgController: BackgroundController) {
            self.appModel = appModel
            self.bgController = bgController
        }

        var body: some View {
            ZStack {
                BackgroundView(opacity: bgController.windowOpacity)
                ScanLinesBackground(opacity: 0.014)
                    .allowsHitTesting(false)
                ContentView()
                    .environmentObject(appModel)
                    .environmentObject(bgController)
                // CornerBrackets removed — they conflicted with the
                // workspace surface's rounded hairline (different shape +
                // different inset), reading as a misaligned double border.
            }
            .environmentObject(appModel)
            .environmentObject(bgController)
        }
    }

    private func installTitlebarDoubleClickHandler() {
        guard let window else { return }
        titlebarDoubleClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self, weak window] event in
            guard let self, let window, event.window === window else { return event }
            guard event.clickCount == 2, self.isTitlebarDoubleClick(event, in: window) else { return event }
            self.togglePseudoFullscreen()
            return nil
        }
    }

    private func isTitlebarDoubleClick(_ event: NSEvent, in window: NSWindow) -> Bool {
        // Work entirely in window coordinates: event.locationInWindow and
        // window.contentLayoutRect are already window-coord (y-up). The
        // previous version converted to contentView coords, but the hosting
        // view is flipped (NSHostingView default for SwiftUI), which made
        // `point.y >= contentLayoutRect.maxY` always false in live use —
        // double-click was never detected. Unit tests still passed because
        // they fed window-coord-shaped values directly into the hit test
        // struct, bypassing the flipped conversion bug.
        let point = event.locationInWindow
        let hitTest = PseudoFullscreenTitlebarHitTest(
            contentBounds: NSRect(origin: .zero, size: window.frame.size),
            contentLayoutRect: window.contentLayoutRect,
            excludedFrames: titlebarInteractiveFrames
        )
        return hitTest.containsTitlebarPoint(point)
    }

    /// Content hosted under the transparent titlebar can publish interactive
    /// regions (tabs, the new-tab button, sidebar controls) in WINDOW
    /// coordinates. The double-click fallback then leaves those controls
    /// alone instead of swallowing their second click as pseudo-fullscreen.
    ///
    /// SwiftUI integration should report frames after layout and whenever the
    /// sidebar density/window size changes:
    /// `MainWindowController.publishTitlebarInteractiveFrames(frames, in: window)`.
    static func publishTitlebarInteractiveFrames(
        _ frames: [NSRect],
        in window: NSWindow
    ) {
        NotificationCenter.default.post(
            name: .nustoTitlebarInteractiveRegionsChanged,
            object: window,
            userInfo: [
                TitlebarInteractiveRegionUpdate.framesKey:
                    frames.map(NSValue.init(rect:))
            ]
        )
    }

    private func installTitlebarInteractiveRegionObserver() {
        guard let window else { return }
        titlebarInteractiveRegionObserver = NotificationCenter.default.addObserver(
            forName: .nustoTitlebarInteractiveRegionsChanged,
            object: window,
            queue: .main
        ) { [weak self] note in
            let values = note.userInfo?[
                TitlebarInteractiveRegionUpdate.framesKey
            ] as? [NSValue]
            let frames = values?.map(\.rectValue) ?? []
            MainActor.assumeIsolated {
                self?.titlebarInteractiveFrames = frames
            }
        }
    }

    private func togglePseudoFullscreen() {
        guard let window else { return }
        let current = window.frame
        let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? current
        let fallback = NSRect(x: current.midX - 500, y: current.midY - 350, width: 1000, height: 700)
        let next = pseudoFullscreenState.nextFrame(current: current, visibleFrame: visible, fallbackFrame: fallback)
        window.setFrame(next, display: true, animate: true)
    }

}

private enum TitlebarInteractiveRegionUpdate {
    static let framesKey = "frames"
}

/// NSWindow that refuses titlebar drags starting inside the reported
/// interactive regions (tab strip). SwiftUI content in the titlebar drag
/// region gets its mouseDown, but AppKit still routes the drag to
/// `performDrag(with:)` — preempting the view's own DragGesture — and never
/// consults `mouseDownCanMoveWindow`. Suppressing performDrag keeps the
/// window put and lets the full event stream reach the control.
private final class NustoWindow: NSWindow {
    /// Window-coordinate regions where a drag must not move the window.
    var dragExclusionFrames: () -> [NSRect] = { [] }

    override func performDrag(with event: NSEvent) {
        let point = event.locationInWindow
        if dragExclusionFrames().contains(where: { $0.contains(point) }) {
            return
        }
        super.performDrag(with: event)
    }
}

extension Notification.Name {
    static let nustoTitlebarInteractiveRegionsChanged =
        Notification.Name("nusto.titlebarInteractiveRegionsChanged")
}
