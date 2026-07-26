// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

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

    var body: some View {
        if !items.isEmpty {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(Color.white.opacity(0.06))
                    .frame(height: 0.5)
                    .padding(.horizontal, isCompact ? 8 : 10)

                statusItems
                    .padding(.horizontal, isCompact ? 8 : 10)
                    .padding(.vertical, 8)
            }
            .fixedSize(horizontal: false, vertical: true)
            .overlay(alignment: .bottomTrailing) {
                statusPopover
                    // The panel is 320pt wide. Align its leading edge 8pt
                    // beyond the sidebar without using a native popover arrow,
                    // so compact and detailed modes share one stable shape.
                    .offset(x: 328)
            }
            .onExitCommand { activePopover = nil }
            .onChange(of: items) { visible in
                if let activePopover, !visible.contains(activePopover) {
                    self.activePopover = nil
                }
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
                HStack(spacing: isCompact ? 4 : 5) {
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
            SidebarStatusPopoverShell {
                QuotaStatusPopover(
                    poller: appModel.quotaPoller,
                    quotaSettings: appModel.settings.quota,
                    grokState: appModel.grokBillingState
                )
            }
            .transition(.opacity.combined(with: .offset(y: 6)))
        } else if activePopover == .remote {
            SidebarStatusPopoverShell {
                RemoteStatusPopover(controller: appModel.remote)
            }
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
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .frame(width: 320, alignment: .leading)
            .background(VisualEffect(material: .hudWindow, blending: .behindWindow))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.5), radius: 24, x: 0, y: 16)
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
