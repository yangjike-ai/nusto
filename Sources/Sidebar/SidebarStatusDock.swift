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

    var body: some View {
        if !items.isEmpty {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(Color.white.opacity(0.06))
                    .frame(height: 0.5)
                    .padding(.horizontal, isCompact ? 8 : 10)

                statusItems
                    .padding(.horizontal, isCompact ? 0 : 10)
                    .padding(.vertical, 8)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Status")
        }
    }

    private var mode: Mode { Mode(isCompact: isCompact) }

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
        if mode == .compact {
            VStack(spacing: 4) {
                itemViews
            }
            .frame(maxWidth: .infinity)
        } else {
            VStack(spacing: 5) {
                itemViews
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var itemViews: some View {
        if items.contains(.quota) {
            QuotaBarView(
                poller: appModel.quotaPoller,
                quotaSettings: appModel.settings.quota,
                grokState: appModel.grokBillingState,
                isCompact: isCompact
            )
        }
        if items.contains(.remote) {
            RemoteStatusButton(
                controller: appModel.remote,
                isCompact: isCompact
            )
        }
        if items.contains(.update) {
            UpdateStatusButton(
                controller: appModel.update,
                isCompact: isCompact
            )
        }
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
