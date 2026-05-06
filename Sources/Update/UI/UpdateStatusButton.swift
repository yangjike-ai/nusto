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
        "Nusto \(ready.targetVersion) update available"
    }
}

struct UpdateStatusButton: View {
    @ObservedObject var controller: UpdateController
    @State private var showingPopover = false

    var body: some View {
        if case .readyToInstall(let ready) = controller.state {
            Button {
                showingPopover.toggle()
            } label: {
                ZStack {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 14, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Palette.cyan.opacity(0.78))
                        .frame(width: 24, height: 24)

                    if UpdateStatusPresentation.needsAttention(ready) {
                        Circle()
                            .fill(Palette.warning)
                            .overlay(
                                Circle()
                                    .stroke(Palette.background.opacity(0.95), lineWidth: 1)
                            )
                            .frame(width: 6, height: 6)
                            .frame(width: 24, height: 24, alignment: .topTrailing)
                            .offset(x: -1, y: 1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(UpdateStatusPresentation.accessibilityLabel(for: ready))
            .accessibilityLabel(UpdateStatusPresentation.accessibilityLabel(for: ready))
            .accessibilityValue("Current \(ready.currentVersion), update \(ready.targetVersion)")
            .accessibilityHint("Opens update install confirmation")
            .popover(isPresented: $showingPopover, arrowEdge: .top) {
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
                Text("Required update")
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
                Button("Not Now", action: onDismiss)
                    .buttonStyle(.borderless)
                    .foregroundColor(Palette.subtleText)

                Spacer(minLength: 8)

                Button("Install and Relaunch", action: onInstall)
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
                Text("Nusto \(ready.targetVersion)")
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
                    .lineLimit(1)
            }

            Text("Current \(ready.currentVersion) -> \(ready.targetVersion)")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .lineLimit(1)
        }
    }
}
