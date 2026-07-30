// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import AppKit
import SwiftUI

enum SidebarStatusDockLayout {
    static let compactHorizontalPadding: CGFloat = 8
    static let detailedHorizontalPadding: CGFloat = 10
    static let compactPrimarySpacing: CGFloat = 4
    static let detailedPrimarySpacing: CGFloat = 5
    static let quotaPopoverWidth: CGFloat = 360
    static let remotePopoverWidth: CGFloat = 320
    static let popoverGap: CGFloat = 8

    static func primaryItemWidth(
        sidebarWidth: CGFloat,
        isCompact: Bool,
        itemCount: Int
    ) -> CGFloat {
        guard itemCount > 0 else { return 0 }
        let horizontalPadding = isCompact
            ? compactHorizontalPadding
            : detailedHorizontalPadding
        let spacing = isCompact
            ? compactPrimarySpacing
            : detailedPrimarySpacing
        return max(
            0,
            (sidebarWidth
                - 2 * horizontalPadding
                - CGFloat(itemCount - 1) * spacing)
                / CGFloat(itemCount)
        )
    }

    static func shouldDismissPopover(
        clickPoint: CGPoint,
        dockFrame: CGRect,
        popoverFrame: CGRect
    ) -> Bool {
        guard !dockFrame.isNull else { return false }
        return !dockFrame.contains(clickPoint)
            && (popoverFrame.isNull || !popoverFrame.contains(clickPoint))
    }
}

/// Fixed sidebar footer for app-level status controls. `SidebarShell` owns
/// placement (after its workspace ScrollView); this view owns only the
/// compact/detailed presentation so status behavior stays identical in both
/// sidebar densities.
struct SidebarStatusDock: View {
    enum Mode: Equatable {
        case compact
        case detailed

        init(isCompact: Bool) {
            self = isCompact ? .compact : .detailed
        }

        var showsText: Bool { self == .detailed }
    }

    enum Item: Equatable {
        case quota
        case remote
        case update
    }

    @EnvironmentObject private var appModel: AppModel
    let isCompact: Bool
    @State private var activePopover: Item?
    @StateObject private var clickAwayMonitor = SidebarStatusClickAwayMonitor()

    var body: some View {
        if !items.isEmpty {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(Color.white.opacity(0.06))
                    .frame(height: 0.5)
                    .padding(
                        .horizontal,
                        isCompact
                            ? SidebarStatusDockLayout.compactHorizontalPadding
                            : SidebarStatusDockLayout.detailedHorizontalPadding
                    )

                statusItems
                    .padding(
                        .horizontal,
                        isCompact
                            ? SidebarStatusDockLayout.compactHorizontalPadding
                            : SidebarStatusDockLayout.detailedHorizontalPadding
                    )
                    .padding(.vertical, 8)
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(
                SidebarStatusWindowFrameReader { frame, window in
                    clickAwayMonitor.updateDockFrame(frame, window: window)
                }
            )
            .overlay(alignment: .bottomTrailing) {
                statusPopover
                    // Align the panel's leading edge 8pt beyond the sidebar
                    // without a rendering-only offset. The frame reader then
                    // observes the same coordinates the user clicks.
                    .alignmentGuide(.trailing) { dimensions in
                        dimensions[.leading] - SidebarStatusDockLayout.popoverGap
                    }
            }
            .onExitCommand { activePopover = nil }
            .onChange(of: activePopover) { item in
                clickAwayMonitor.setActive(item != nil) {
                    dismissPopover()
                }
            }
            .onChange(of: items) { visible in
                if let activePopover, !visible.contains(activePopover) {
                    self.activePopover = nil
                }
            }
            .onDisappear {
                clickAwayMonitor.setActive(false)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Status")
        }
    }

    private var items: [Item] {
        Self.visibleItems(
            showsQuota: appModel.settings.quota.showInTitlebar
                && QuotaBarView.visibleProviderCount(
                    snapshot: appModel.quotaPoller.snapshot,
                    grokState: appModel.grokBillingState,
                    settings: appModel.settings.quota
                ) > 0,
            showsRemote: appModel.settings.remote.show,
            updateState: appModel.update.state
        )
    }

    @ViewBuilder
    private var statusItems: some View {
        VStack(spacing: 5) {
            if Self.showsUpdate(in: items) {
                UpdateStatusButton(
                    controller: appModel.update,
                    isCompact: isCompact
                )
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(0.025))
                )
            }

            if !primaryItems.isEmpty {
                HStack(
                    spacing: isCompact
                        ? SidebarStatusDockLayout.compactPrimarySpacing
                        : SidebarStatusDockLayout.detailedPrimarySpacing
                ) {
                    primaryItemViews
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var primaryItems: [Item] {
        Self.primaryItems(in: items)
    }

    @ViewBuilder
    private var primaryItemViews: some View {
        if primaryItems.contains(.quota) {
            QuotaBarView(
                poller: appModel.quotaPoller,
                quotaSettings: appModel.settings.quota,
                grokState: appModel.grokBillingState,
                isCompact: isCompact,
                isPresented: activePopover == .quota,
                action: { togglePopover(.quota) }
            )
            .frame(maxWidth: .infinity)
        }
        if primaryItems.contains(.remote) {
            RemoteStatusButton(
                controller: appModel.remote,
                isCompact: isCompact,
                isPresented: activePopover == .remote,
                action: { togglePopover(.remote) }
            )
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private var statusPopover: some View {
        if activePopover == .quota {
            SidebarStatusPopoverShell(
                width: SidebarStatusDockLayout.quotaPopoverWidth
            ) {
                QuotaStatusPopover(
                    poller: appModel.quotaPoller,
                    quotaSettings: appModel.settings.quota,
                    grokState: appModel.grokBillingState
                )
            }
            .background(
                SidebarStatusWindowFrameReader { frame, _ in
                    clickAwayMonitor.updatePopoverFrame(frame)
                }
            )
            .transition(.opacity.combined(with: .offset(y: 6)))
        } else if activePopover == .remote {
            SidebarStatusPopoverShell(
                width: SidebarStatusDockLayout.remotePopoverWidth
            ) {
                RemoteStatusPopover(controller: appModel.remote)
            }
            .background(
                SidebarStatusWindowFrameReader { frame, _ in
                    clickAwayMonitor.updatePopoverFrame(frame)
                }
            )
            .transition(.opacity.combined(with: .offset(y: 6)))
        }
    }

    private func togglePopover(_ item: Item) {
        withAnimation(
            nustoAnimation(
                .nustoInline,
                reduceMotion: appModel.settings.appearance.reduceMotion
            )
        ) {
            activePopover = activePopover == item ? nil : item
        }
    }

    private func dismissPopover() {
        guard activePopover != nil else { return }
        withAnimation(
            nustoAnimation(
                .nustoInline,
                reduceMotion: appModel.settings.appearance.reduceMotion
            )
        ) {
            activePopover = nil
        }
    }

    static func primaryItems(in items: [Item]) -> [Item] {
        items.filter { $0 == .quota || $0 == .remote }
    }

    static func showsUpdate(in items: [Item]) -> Bool {
        items.contains(.update)
    }

    static func visibleItems(
        showsQuota: Bool,
        showsRemote: Bool,
        updateState: UpdateState
    ) -> [Item] {
        var result: [Item] = []
        if showsQuota { result.append(.quota) }
        if showsRemote { result.append(.remote) }
        if UpdateStatusPresentation.showsTitlebarButton(for: updateState) {
            result.append(.update)
        }
        return result
    }
}

private struct SidebarStatusPopoverShell<Content: View>: View {
    let width: CGFloat
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
    }

    var body: some View {
        if reduceTransparency {
            base
                .background(shape.fill(Palette.surface))
                .overlay(border)
                .shadow(color: .black.opacity(0.5), radius: 24, x: 0, y: 16)
        } else if #available(macOS 26.0, *) {
            // Liquid Glass. The app appearance is pinned to darkAqua (see
            // NustoApp.runAppKitApp), so the glass always renders dark. The
            // window's near-invisible backgroundColor (white at 0.001, kept
            // for shadow rendering) does not tint the glass.
            base
                .glassEffect(.regular, in: shape)
                .overlay(border)
                .shadow(color: .black.opacity(0.5), radius: 24, x: 0, y: 16)
        } else {
            // .withinWindow, not .behindWindow: the popover floats over the
            // terminal panel, so the material must sample in-window content.
            // .behindWindow skips the window and samples the desktop, which
            // made the popover turn white over light wallpapers.
            base
                .background(VisualEffect(material: .hudWindow, blending: .withinWindow))
                .overlay(border)
                .clipShape(shape)
                .shadow(color: .black.opacity(0.5), radius: 24, x: 0, y: 16)
        }
    }

    private var base: some View {
        content()
            .frame(width: width, alignment: .leading)
    }

    private var border: some View {
        shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
    }
}

private struct QuotaStatusPopover: View {
    @ObservedObject var poller: QuotaPoller
    let quotaSettings: SettingsModel.Quota
    let grokState: GrokBillingLoadState

    var body: some View {
        QuotaTooltipContent(
            snapshot: poller.snapshot,
            status: poller.status,
            freshness: poller.freshness,
            quotaSettings: quotaSettings,
            grokState: grokState
        )
        .padding(14)
    }
}

@MainActor
private final class SidebarStatusClickAwayMonitor: ObservableObject {
    nonisolated(unsafe) private var eventMonitor: Any?
    private var dockFrame: CGRect = .null
    private var popoverFrame: CGRect = .null
    private weak var window: NSWindow?
    private var onDismiss: (() -> Void)?

    func updateDockFrame(_ frame: CGRect, window: NSWindow?) {
        dockFrame = frame
        self.window = window
    }

    func updatePopoverFrame(_ frame: CGRect) {
        popoverFrame = frame
    }

    func setActive(_ isActive: Bool, onDismiss: (() -> Void)? = nil) {
        if isActive {
            self.onDismiss = onDismiss
            installIfNeeded()
        } else {
            remove()
        }
    }

    private func installIfNeeded() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self else { return event }
            guard event.window === self.window else {
                self.requestDismiss()
                return event
            }
            if SidebarStatusDockLayout.shouldDismissPopover(
                clickPoint: event.locationInWindow,
                dockFrame: self.dockFrame,
                popoverFrame: self.popoverFrame
            ) {
                self.requestDismiss()
            }
            return event
        }
    }

    private func requestDismiss() {
        let callback = onDismiss
        DispatchQueue.main.async {
            callback?()
        }
    }

    private func remove() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        popoverFrame = .null
        onDismiss = nil
    }

    deinit {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
        }
    }
}

private struct SidebarStatusWindowFrameReader: NSViewRepresentable {
    let onChange: @MainActor (CGRect, NSWindow?) -> Void

    func makeNSView(context: Context) -> SidebarStatusFrameReportingView {
        SidebarStatusFrameReportingView(onChange: onChange)
    }

    func updateNSView(
        _ nsView: SidebarStatusFrameReportingView,
        context: Context
    ) {
        nsView.onChange = onChange
        nsView.reportFrame()
    }
}

private final class SidebarStatusFrameReportingView: NSView {
    var onChange: @MainActor (CGRect, NSWindow?) -> Void

    init(onChange: @escaping @MainActor (CGRect, NSWindow?) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reportFrame()
    }

    override func layout() {
        super.layout()
        reportFrame()
    }

    func reportFrame() {
        guard let window else { return }
        let frame = convert(bounds, to: nil)
        DispatchQueue.main.async { [weak self, weak window] in
            self?.onChange(frame, window)
        }
    }
}
