import AppKit
import SwiftUI

enum RemoteStatusPresentation {
    static func title(for state: RemoteConnectionState) -> String {
        switch state {
        case .unregistered:
            "Remote not registered"
        case .disabled:
            "Remote disabled"
        case .connecting:
            "Remote connecting"
        case .connected:
            "Remote connected"
        case .disconnecting:
            "Remote disconnecting"
        case .error(let message):
            message
        }
    }

    static func subtitle(for snapshot: RemoteControllerSnapshot) -> String {
        let sessions = count(snapshot.aiSessionCount, singular: "AI session")
        let pending = count(snapshot.pendingPairingRequests.count, singular: "pending approval")
        if snapshot.pendingPairingRequests.isEmpty {
            switch snapshot.connectionState {
            case .unregistered:
                return "Register this Mac"
            case .disabled:
                return "Off"
            case .connected where snapshot.aiSessionCount > 0:
                return sessions
            case .connected:
                return snapshot.connectedDeviceNames.isEmpty ? "No phones connected" : count(snapshot.connectedDeviceNames.count, singular: "phone")
            default:
                return title(for: snapshot.connectionState)
            }
        }
        return snapshot.aiSessionCount > 0 ? "\(sessions), \(pending)" : pending
    }

    static func needsAttention(_ snapshot: RemoteControllerSnapshot) -> Bool {
        !snapshot.pendingPairingRequests.isEmpty
    }

    @MainActor
    static func tint(for state: RemoteConnectionState) -> Color {
        switch state {
        case .connected:
            Palette.success
        case .connecting, .disconnecting:
            Palette.warning
        case .error:
            Palette.alertRed
        case .unregistered, .disabled:
            Palette.subtleText
        }
    }

    private static func count(_ value: Int, singular: String) -> String {
        value == 1 ? "1 \(singular)" : "\(value) \(singular)s"
    }
}

struct RemoteStatusButton: View {
    @ObservedObject var controller: RemoteController
    @State private var showingPopover = false

    var body: some View {
        Button {
            showingPopover.toggle()
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(RemoteStatusPresentation.tint(for: controller.snapshot.connectionState))
                    .frame(width: 24, height: 24)
                if RemoteStatusPresentation.needsAttention(controller.snapshot) {
                    Circle()
                        .fill(Palette.warning)
                        .frame(width: 6, height: 6)
                        .offset(x: -2, y: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(RemoteStatusPresentation.title(for: controller.snapshot.connectionState))
        .popover(isPresented: $showingPopover, arrowEdge: .top) {
            RemoteStatusPopover(controller: controller)
        }
    }
}

private struct RemoteStatusPopover: View {
    @ObservedObject var controller: RemoteController

    private var snapshot: RemoteControllerSnapshot { controller.snapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Toggle("Enabled", isOn: Binding(
                get: { toggleValue },
                set: { controller.setEnabled($0) }
            ))
            .disabled(snapshot.connectionState == .unregistered)
            .font(Typography.body)

            if !snapshot.connectedDeviceNames.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("PHONES")
                        .font(Typography.sectionLabel)
                        .foregroundColor(Palette.cyan)
                        .tracking(LetterSpacing.sectionLabel)
                    ForEach(snapshot.connectedDeviceNames, id: \.self) { name in
                        Text(name)
                            .font(Typography.body)
                            .foregroundColor(Palette.foreground)
                    }
                }
            }

            if !snapshot.pendingPairingRequests.isEmpty {
                pendingApprovals
            }

            Divider().background(Palette.subtleText)

            Button("Remote Settings") {
                NSApp.sendAction(NSSelectorFromString("showSettingsWindow:"), to: nil, from: nil)
            }
            .buttonStyle(.borderless)
            .foregroundColor(Palette.cyan)
        }
        .padding(16)
        .frame(minWidth: 260)
        .background(Palette.background)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Circle()
                    .fill(RemoteStatusPresentation.tint(for: snapshot.connectionState))
                    .frame(width: 7, height: 7)
                Text(RemoteStatusPresentation.title(for: snapshot.connectionState))
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
            }
            Text(RemoteStatusPresentation.subtitle(for: snapshot))
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
        }
    }

    private var pendingApprovals: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("PENDING")
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.warning)
                .tracking(LetterSpacing.sectionLabel)
            ForEach(snapshot.pendingPairingRequests) { request in
                VStack(alignment: .leading, spacing: 6) {
                    Text(request.displayName)
                        .font(Typography.body)
                        .foregroundColor(Palette.foreground)
                    Text(request.userAgent)
                        .font(Typography.tag)
                        .foregroundColor(Palette.subtleText)
                    HStack(spacing: 8) {
                        Button("Approve") { Task { await controller.approve(request) } }
                        Button("Reject") { Task { await controller.reject(request) } }
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    private var toggleValue: Bool {
        switch snapshot.connectionState {
        case .unregistered, .disabled:
            false
        case .connecting, .connected, .disconnecting, .error:
            true
        }
    }
}
