import SwiftUI

enum UpdateStatusPresentation {
    static func showsTitlebarButton(for state: UpdateState) -> Bool {
        if case .readyToInstall = state {
            return true
        }
        return false
    }

    static func needsAttention(_ ready: UpdateReady) -> Bool {
        if ready.mandatory {
            return true
        }
        guard let minSupportedVersion = ready.minSupportedVersion else {
            return false
        }
        return UpdateSemanticVersion(minSupportedVersion) > UpdateSemanticVersion(ready.currentVersion)
    }

    static func accessibilityLabel(for ready: UpdateReady) -> String {
        String(format: String(localized: "update.titlebar.a11y"), ready.targetVersion)
    }
}

struct UpdateStatusButton: View {
    @ObservedObject var controller: UpdateController
    let isCompact: Bool
    @State private var showingPopover = false

    init(controller: UpdateController, isCompact: Bool) {
        self.controller = controller
        self.isCompact = isCompact
    }

    var body: some View {
        if case .readyToInstall(let ready) = controller.state {
            let attention = UpdateStatusPresentation.needsAttention(ready)
            Button {
                showingPopover.toggle()
            } label: {
                if isCompact {
                    statusIcon(attention: attention)
                } else {
                    HStack(spacing: 8) {
                        statusIcon(attention: attention)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(String(localized: "update.titlebar.label"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(
                                    attention ? Palette.warning : Palette.foreground
                                )
                            Text("\(ready.currentVersion) → \(ready.targetVersion)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(Palette.subtleText)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.white.opacity(showingPopover ? 0.055 : 0.025))
                    )
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .help(UpdateStatusPresentation.accessibilityLabel(for: ready))
            .accessibilityLabel(UpdateStatusPresentation.accessibilityLabel(for: ready))
            .accessibilityValue(String(format: String(localized: "update.titlebar.a11y.value"),
                                       ready.currentVersion, ready.targetVersion))
            .accessibilityHint(String(localized: "update.titlebar.a11y.hint"))
            .popover(isPresented: $showingPopover, arrowEdge: .trailing) {
                UpdateStatusPopover(
                    ready: ready,
                    onInstall: {
                        showingPopover = false
                        controller.installReadyUpdate()
                    },
                    onDismiss: {
                        showingPopover = false
                    }
                )
            }
        }
    }

    private func statusIcon(attention: Bool) -> some View {
        ZStack {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 14, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(
                    attention ? Palette.warning : Palette.cyan.opacity(0.78)
                )
                .frame(width: 28, height: 28)

            if attention {
                Circle()
                    .fill(Palette.warning)
                    .overlay(
                        Circle()
                            .stroke(Palette.background.opacity(0.95), lineWidth: 1)
                    )
                    .frame(width: 6, height: 6)
                    .frame(width: 28, height: 28, alignment: .topTrailing)
                    .offset(x: -1, y: 1)
            }
        }
        .contentShape(Rectangle())
        .opacity(showingPopover ? 0.96 : 0.72)
    }
}

private struct UpdateStatusPopover: View {
    let ready: UpdateReady
    let onInstall: () -> Void
    let onDismiss: () -> Void

    private var needsAttention: Bool {
        UpdateStatusPresentation.needsAttention(ready)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if needsAttention {
                Text(String(localized: "update.popover.requiredUpdate"))
                    .font(Typography.sectionLabel)
                    .foregroundColor(Palette.warning)
                    .tracking(LetterSpacing.sectionLabel)
            }

            if let notes = ready.notes?.trimmingCharacters(in: .whitespacesAndNewlines),
               !notes.isEmpty {
                Text(notes)
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button(String(localized: "update.popover.notNow"), action: onDismiss)
                    .buttonStyle(.borderless)
                    .foregroundColor(Palette.subtleText)

                Spacer(minLength: 8)

                Button(String(localized: "update.popover.installRelaunch"), action: onInstall)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 286, alignment: .leading)
        .background(Palette.background)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(needsAttention ? Palette.warning : Palette.cyan)
                Text(String(format: String(localized: "update.popover.title"), ready.targetVersion))
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
                    .lineLimit(1)
            }

            Text(String(format: String(localized: "update.popover.versionDelta"),
                        ready.currentVersion, ready.targetVersion))
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .lineLimit(1)
        }
    }
}
