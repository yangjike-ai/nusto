// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

struct GrokPermissionSelection: Equatable {
    var trackStatus: Bool
    var readAccountUsage: Bool
}

/// One-time, caller-owned Grok detection prompt. The view does not persist
/// settings or install integrations: AppDelegate/AppModel decides when it is
/// shown and applies the two independent choices using one shared home
/// generation.
struct GrokPermissionPrompt: View {
    @State private var selection: GrokPermissionSelection
    let onConfirm: (Bool, Bool) -> Void
    let onNotNow: () -> Void

    init(
        initialTrackStatus: Bool,
        initialReadAccountUsage: Bool,
        onConfirm: @escaping (Bool, Bool) -> Void,
        onNotNow: @escaping () -> Void
    ) {
        _selection = State(initialValue: GrokPermissionSelection(
            trackStatus: initialTrackStatus,
            readAccountUsage: initialReadAccountUsage
        ))
        self.onConfirm = onConfirm
        self.onNotNow = onNotNow
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                AIIcon(kind: .grok)
                    .scaleEffect(1.65)
                    .frame(width: 26, height: 26)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "grok.permission.title"))
                        .font(.title2.weight(.semibold))
                        .foregroundColor(Palette.foreground)
                    Text(String(localized: "grok.permission.subtitle"))
                        .font(Typography.tag)
                        .foregroundColor(Palette.subtleText)
                }
            }

            VStack(spacing: 10) {
                permissionRow(
                    title: String(localized: "grok.permission.tracking.title"),
                    detail: String(localized: "grok.permission.tracking.detail"),
                    isOn: $selection.trackStatus
                )
                permissionRow(
                    title: String(localized: "grok.permission.usage.title"),
                    detail: String(localized: "grok.permission.usage.detail"),
                    isOn: $selection.readAccountUsage
                )
            }

            Text(String(localized: "grok.permission.privacy"))
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button(String(localized: "grok.permission.notNow"), role: .cancel) {
                    onNotNow()
                }
                .buttonStyle(SettingsActionButtonStyle(kind: .secondary))
                Spacer()
                Button(String(localized: "grok.permission.confirm")) {
                    Self.submit(selection: selection, onConfirm: onConfirm)
                }
                .buttonStyle(SettingsActionButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(26)
        .frame(width: 500, alignment: .topLeading)
        .glassSurface(cornerRadius: 12)
        .accessibilityElement(children: .contain)
    }

    private func permissionRow(
        title: String,
        detail: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
                Text(detail)
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 18)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .accessibilityLabel(title)
                .accessibilityHint(detail)
        }
        .padding(14)
        .settingsInsetSurface(cornerRadius: 8)
    }

    static func submit(
        selection: GrokPermissionSelection,
        onConfirm: (Bool, Bool) -> Void
    ) {
        onConfirm(selection.trackStatus, selection.readAccountUsage)
    }
}
