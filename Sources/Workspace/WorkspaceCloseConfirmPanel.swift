// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Confirmation card surfaced before destroying a workspace that's still
/// running AI sessions. Hosted by ContentView inside a `ModalScrim`, so
/// the dim scrim + scrim-tap-to-cancel come for free; this view only
/// owns the panel itself (frosted-glass surface, copy, two buttons).
///
/// Visual notes:
/// - `.regularMaterial` mirrors the Atlas overlay's panel treatment so
///   modals across the app feel like one family.
/// - 320pt wide is the ergonomic sweet spot for two-button confirms on
///   macOS — narrower truncates the workspace name, wider feels heavy
///   for a yes/no prompt.
struct WorkspaceCloseConfirmPanel: View {
    let request: PendingWorkspaceClose
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(format: String(localized: "workspace.close.confirm.title"), request.name))
                .font(Typography.body.weight(.semibold))
                .foregroundColor(.white)
                .lineLimit(2)
                .truncationMode(.tail)

            Text(messageBody)
                .font(Typography.body)
                .foregroundColor(Palette.subtleText)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Spacer()
                Button(String(localized: "common.cancel"), role: .cancel) { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "common.close"), role: .destructive) { onConfirm() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 320)
        .background(
            // Frosted-glass surface — `.regularMaterial` blurs the
            // workspace content behind the scrim so the panel reads
            // as a translucent card rather than a flat rectangle.
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.35), radius: 24, x: 0, y: 12)
        .onExitCommand { onCancel() }
    }

    private var messageBody: String {
        let n = request.aiCount
        let plural = n == 1
            ? String(localized: "workspace.close.confirm.aiSession.one")
            : String(localized: "workspace.close.confirm.aiSession.many")
        return String(format: String(localized: "workspace.close.confirm.body"), n, plural)
    }
}

/// Confirmation card surfaced before destroying a tab that still has active
/// AI sessions. Reuses the same visual treatment and localized copy as
/// `WorkspaceCloseConfirmPanel` — the title format ("Close "X"?") and
/// AI-session body are tab-name-agnostic.
struct TabCloseConfirmPanel: View {
    let pending: PendingTabClose
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(format: String(localized: "workspace.close.confirm.title"), pending.name))
                .font(Typography.body.weight(.semibold))
                .foregroundColor(.white)
                .lineLimit(2)
                .truncationMode(.tail)

            Text(messageBody)
                .font(Typography.body)
                .foregroundColor(Palette.subtleText)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Spacer()
                Button(String(localized: "common.cancel"), role: .cancel) { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "common.close"), role: .destructive) { onConfirm() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 320)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.35), radius: 24, x: 0, y: 12)
        .onExitCommand { onCancel() }
    }

    private var messageBody: String {
        let n = pending.aiCount
        let plural = n == 1
            ? String(localized: "workspace.close.confirm.aiSession.one")
            : String(localized: "workspace.close.confirm.aiSession.many")
        return String(format: String(localized: "workspace.close.confirm.body"), n, plural)
    }
}
