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
final class MainWindowController: NSWindowController {
    let id: UUID
    private let appModel: AppModel
    private let bgController: BackgroundController
    private var titlebarAccessory: NSTitlebarAccessoryViewController?
    private var titlebarHost: NSHostingView<TitlebarAccessoryView>?
    private var titlebarSettingsCancellable: AnyCancellable?
    private var pseudoFullscreenState = PseudoFullscreenState()
    // NSEvent monitor handles are non-Sendable but only touched on the main
    // thread; deinit reads this once for cleanup.
    nonisolated(unsafe) private var titlebarDoubleClickMonitor: Any?

    init(appModel: AppModel, bgController: BackgroundController) {
        self.id = UUID()
        self.appModel = appModel
        let bg = bgController
        self.bgController = bg

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // Opaque window with the nusto base color as fallback. Without this,
        // the title bar area shows through to the desktop / windows behind
        // (because titlebarAppearsTransparent + fullSizeContentView remove
        // AppKit's standard chrome and the only thing covering it is the
        // BackgroundView NSVisualEffectView at user-controlled alpha < 1).
        window.isOpaque = true
        window.backgroundColor = NSColor(red: 10/255, green: 10/255, blue: 15/255, alpha: 1.0)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.title = "Nusto"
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
        addQuotaBarAccessory()
        installTitlebarDoubleClickHandler()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let titlebarDoubleClickMonitor {
            NSEvent.removeMonitor(titlebarDoubleClickMonitor)
        }
    }

    /// Wrapping the hosting root in a SwiftUI View struct (rather than an
    /// inline ZStack literal) is what makes BackgroundView re-render when
    /// BackgroundController publishes a new opacity / blur value. Without
    /// this, the NSVisualEffectView keeps its initial settings forever.
    private struct WindowRootView: View {
        let appModel: AppModel
        @ObservedObject var bgController: BackgroundController

        init(appModel: AppModel, bgController: BackgroundController) {
            self.appModel = appModel
            self.bgController = bgController
        }

        var body: some View {
            ZStack {
                BackgroundView(opacity: bgController.windowOpacity,
                               blurRadius: bgController.blurRadius)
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

    private func addQuotaBarAccessory() {
        guard let window else { return }
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .right
        let width = Self.titlebarAccessoryWidth(for: appModel.settings)
        let host = NSHostingView(
            rootView: TitlebarAccessoryView(appModel: appModel, width: width)
        )
        // Same sizing-options fix as the main hosting view.
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: width, height: 28)
        accessory.view = host
        titlebarAccessory = accessory
        titlebarHost = host
        updateTitlebarAccessory(for: appModel.settings)
        window.addTitlebarAccessoryViewController(accessory)

        titlebarSettingsCancellable = appModel.$settings
            .sink { [weak self] settings in
                self?.updateTitlebarAccessory(for: settings)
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
        guard let contentView = window.contentView else { return false }
        let point = contentView.convert(event.locationInWindow, from: nil)
        let contentLayoutRect = contentView.convert(window.contentLayoutRect, from: nil)
        let hitTest = PseudoFullscreenTitlebarHitTest(
            contentBounds: contentView.bounds,
            contentLayoutRect: contentLayoutRect,
            accessoryFrame: titlebarAccessoryFrame(in: contentView)
        )
        return hitTest.containsTitlebarPoint(point)
    }

    private func titlebarAccessoryFrame(in contentView: NSView) -> NSRect? {
        guard let accessoryView = titlebarAccessory?.view,
              !accessoryView.isHidden,
              accessoryView.window === contentView.window
        else { return nil }
        let windowFrame = accessoryView.convert(accessoryView.bounds, to: nil)
        return contentView.convert(windowFrame, from: nil)
    }

    private func togglePseudoFullscreen() {
        guard let window else { return }
        let current = window.frame
        let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? current
        let fallback = NSRect(x: current.midX - 500, y: current.midY - 350, width: 1000, height: 700)
        let next = pseudoFullscreenState.nextFrame(current: current, visibleFrame: visible, fallbackFrame: fallback)
        window.setFrame(next, display: true, animate: true)
    }

    private func updateTitlebarAccessory(for settings: SettingsModel) {
        let width = Self.titlebarAccessoryWidth(for: settings)
        titlebarHost?.rootView = TitlebarAccessoryView(appModel: appModel, width: width)
        titlebarHost?.frame = NSRect(x: 0, y: 0, width: width, height: 28)
        titlebarAccessory?.view.frame = NSRect(x: 0, y: 0, width: width, height: 28)
        titlebarAccessory?.view.isHidden = width == 0
    }

    private static func titlebarAccessoryWidth(for settings: SettingsModel) -> CGFloat {
        let showsRemote = RemoteStatusPresentation.showsTitlebarButton(remoteEnabled: settings.remote.enabled)
        switch (settings.quota.showInTitlebar, showsRemote) {
        case (false, false): return 0
        case (false, true):  return 30
        case (true, false):  return 212
        case (true, true):   return 250
        }
    }

    private struct TitlebarAccessoryView: View {
        @ObservedObject var appModel: AppModel
        let width: CGFloat

        var body: some View {
            HStack(spacing: 6) {
                if appModel.settings.quota.showInTitlebar {
                    QuotaBarView(poller: appModel.quotaPoller)
                        .layoutPriority(1)
                }
                if RemoteStatusPresentation.showsTitlebarButton(remoteEnabled: appModel.settings.remote.enabled) {
                    RemoteStatusButton(controller: appModel.remote)
                }
            }
            .frame(width: width, height: 28, alignment: .trailing)
        }
    }
}
