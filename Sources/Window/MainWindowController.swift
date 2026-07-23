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
    private var titlebarAccessory: NSTitlebarAccessoryViewController?
    private var titlebarHost: NSHostingView<TitlebarAccessoryView>?
    private var titlebarModelCancellable: AnyCancellable?
    private var pseudoFullscreenState = PseudoFullscreenState()
    // NSEvent monitor handles are non-Sendable but only touched on the main
    // thread; deinit reads this once for cleanup.
    nonisolated(unsafe) private var titlebarDoubleClickMonitor: Any?
    private var blurCancellable: AnyCancellable?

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
        addQuotaBarAccessory()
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
                if #available(macOS 14.0, *) {
                    SettingsOpenBridge()
                }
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
        let width = Self.titlebarAccessoryWidth(settings: appModel.settings, updateState: appModel.update.state, quotaSnapshot: appModel.quotaPoller.snapshot)
        let host = NSHostingView(
            rootView: TitlebarAccessoryView(appModel: appModel, width: width)
        )
        // Same sizing-options fix as the main hosting view.
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: width, height: 28)
        accessory.view = host
        titlebarAccessory = accessory
        titlebarHost = host
        updateTitlebarAccessory()
        window.addTitlebarAccessoryViewController(accessory)

        titlebarModelCancellable = appModel.objectWillChange
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.updateTitlebarAccessory()
                }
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
            accessoryFrame: titlebarAccessoryFrameInWindow()
        )
        return hitTest.containsTitlebarPoint(point)
    }

    private func titlebarAccessoryFrameInWindow() -> NSRect? {
        guard let accessoryView = titlebarAccessory?.view,
              !accessoryView.isHidden,
              accessoryView.window === window
        else { return nil }
        // `convert(_, to: nil)` returns window coordinates regardless of the
        // accessory view's flipped state.
        return accessoryView.convert(accessoryView.bounds, to: nil)
    }

    private func togglePseudoFullscreen() {
        guard let window else { return }
        let current = window.frame
        let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? current
        let fallback = NSRect(x: current.midX - 500, y: current.midY - 350, width: 1000, height: 700)
        let next = pseudoFullscreenState.nextFrame(current: current, visibleFrame: visible, fallbackFrame: fallback)
        window.setFrame(next, display: true, animate: true)
    }

    private func updateTitlebarAccessory() {
        let width = Self.titlebarAccessoryWidth(settings: appModel.settings, updateState: appModel.update.state, quotaSnapshot: appModel.quotaPoller.snapshot)
        titlebarHost?.rootView = TitlebarAccessoryView(appModel: appModel, width: width)
        titlebarHost?.frame = NSRect(x: 0, y: 0, width: width, height: 28)
        titlebarAccessory?.view.frame = NSRect(x: 0, y: 0, width: width, height: 28)
        titlebarAccessory?.view.isHidden = width == 0
    }

    /// 12pt of breathing room between the rightmost accessory item and the
    /// titlebar's right edge. Without it the percentages / icons sit flush
    /// with the window border (visually noisy on small windows).
    private static let titlebarAccessoryTrailingInset: CGFloat = 12
    private static let titlebarQuotaWidth: CGFloat = 212
    /// Extra reservation per visible provider beyond the two the base
    /// `titlebarQuotaWidth` was sized for (one icon + "39% / 45%" + divider).
    private static let titlebarQuotaExtraProviderWidth: CGFloat = 80
    private static let titlebarButtonWidth: CGFloat = 24
    /// Update button is wider than the bare 24pt icon to fit the
    /// "有新版本" label rendered next to the arrow glyph.
    private static let titlebarUpdateWidth: CGFloat = 80
    private static let titlebarAccessorySpacing: CGFloat = 6

    private static func titlebarAccessoryWidth(settings: SettingsModel, updateState: UpdateState, visibleQuotaProviders: Int) -> CGFloat {
        let showsRemote = RemoteStatusPresentation.showsTitlebarButton(remoteShow: settings.remote.show)
        let showsUpdate = UpdateStatusPresentation.showsTitlebarButton(for: updateState)
        var itemWidths: [CGFloat] = []
        if settings.quota.effectiveShowInTitlebar {
            // Reservation follows what the bar actually renders (toggle AND
            // data), so an enabled-but-dataless provider leaves no gap.
            let extra = max(0, visibleQuotaProviders - 2)
            itemWidths.append(titlebarQuotaWidth + CGFloat(extra) * titlebarQuotaExtraProviderWidth)
        }
        if showsRemote {
            itemWidths.append(titlebarButtonWidth)
        }
        if showsUpdate {
            itemWidths.append(titlebarUpdateWidth)
        }
        guard !itemWidths.isEmpty else { return 0 }
        let spacing = CGFloat(itemWidths.count - 1) * titlebarAccessorySpacing
        return itemWidths.reduce(0, +) + spacing + titlebarAccessoryTrailingInset
    }

    private static func titlebarAccessoryWidth(settings: SettingsModel, updateState: UpdateState, quotaSnapshot: QuotaSnapshot) -> CGFloat {
        titlebarAccessoryWidth(
            settings: settings,
            updateState: updateState,
            visibleQuotaProviders: QuotaBarView.visibleProviderCount(
                snapshot: quotaSnapshot, settings: settings.quota
            )
        )
    }

    static func titlebarAccessoryWidthForTesting(
        showsQuota: Bool,
        visibleQuotaProviders: Int = 2,
        remoteShow: Bool,
        updateState: UpdateState
    ) -> CGFloat {
        var settings = SettingsModel.defaults
        settings.quota.showInTitlebar = showsQuota
        settings.remote.show = remoteShow
        return titlebarAccessoryWidth(
            settings: settings,
            updateState: updateState,
            visibleQuotaProviders: visibleQuotaProviders
        )
    }

    private struct TitlebarAccessoryView: View {
        @ObservedObject var appModel: AppModel
        let width: CGFloat

        var body: some View {
            HStack(spacing: 6) {
                if appModel.settings.quota.effectiveShowInTitlebar {
                    QuotaBarView(poller: appModel.quotaPoller, quotaSettings: appModel.settings.quota)
                        .layoutPriority(1)
                }
                if RemoteStatusPresentation.showsTitlebarButton(remoteShow: appModel.settings.remote.show) {
                    RemoteStatusButton(controller: appModel.remote)
                }
                if UpdateStatusPresentation.showsTitlebarButton(for: appModel.update.state) {
                    UpdateStatusButton(controller: appModel.update)
                }
            }
            .padding(.trailing, MainWindowController.titlebarAccessoryTrailingInset)
            .frame(width: width, height: 28, alignment: .trailing)
        }
    }
}

@available(macOS 14.0, *)
private struct SettingsOpenBridge: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onReceive(
                NotificationCenter.default.publisher(for: .nustoRequestOpenSettings)
            ) { _ in
                openSettings()
            }
    }
}
