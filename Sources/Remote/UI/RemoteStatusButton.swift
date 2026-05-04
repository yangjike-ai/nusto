import AppKit
import SwiftUI

enum RemoteStatusPresentation {
    static func showsTitlebarButton(remoteEnabled: Bool) -> Bool { remoteEnabled }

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
    static func titlebarTint(for state: RemoteConnectionState) -> Color {
        switch state {
        case .connected:
            Palette.cyan
        case .connecting, .disconnecting:
            Palette.warning
        case .error:
            Palette.alertRed
        case .unregistered, .disabled:
            Palette.subtleText
        }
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
        let snapshot = controller.snapshot
        Button {
            showingPopover.toggle()
        } label: {
            ZStack {
                TerminalSignalIcon(
                    tint: RemoteStatusPresentation.titlebarTint(for: snapshot.connectionState),
                    isActive: snapshot.connectionState == .connected
                )
                .frame(width: 15, height: 15)
                .frame(width: 24, height: 24)

                if let badgeColor = badgeTint(for: snapshot) {
                    Circle()
                        .fill(badgeColor)
                        .overlay(
                            Circle()
                                .stroke(Palette.background.opacity(0.95), lineWidth: 1)
                        )
                        .frame(width: 6, height: 6)
                        .frame(width: 24, height: 24, alignment: .topTrailing)
                        .offset(x: -1, y: 1)
                }

                if showsProgress(for: snapshot.connectionState) {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.42)
                        .tint(Palette.warning)
                        .frame(width: 8, height: 8)
                        .frame(width: 24, height: 24, alignment: .bottomTrailing)
                        .offset(x: -1, y: -1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(RemoteStatusPresentation.title(for: snapshot.connectionState))
        .accessibilityLabel(RemoteStatusPresentation.title(for: snapshot.connectionState))
        .accessibilityValue(RemoteStatusPresentation.subtitle(for: snapshot))
        .accessibilityHint("Opens Remote status and pairing controls")
        .popover(isPresented: $showingPopover, arrowEdge: .top) {
            RemoteStatusPopover(controller: controller)
        }
    }

    private func showsProgress(for state: RemoteConnectionState) -> Bool {
        switch state {
        case .connecting, .disconnecting:
            true
        case .connected, .disabled, .unregistered, .error:
            false
        }
    }

    private func badgeTint(for snapshot: RemoteControllerSnapshot) -> Color? {
        if case .error = snapshot.connectionState {
            return Palette.alertRed
        }
        return RemoteStatusPresentation.needsAttention(snapshot) ? Palette.warning : nil
    }
}

private struct TerminalSignalIcon: View {
    let tint: Color
    let isActive: Bool

    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            let stroke = max(1, size / 15)
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.16, style: .continuous)
                    .stroke(tint.opacity(isActive ? 0.95 : 0.72), lineWidth: stroke)
                    .frame(width: size * 0.68, height: size * 0.52)
                    .position(x: size * 0.34, y: size * 0.54)

                Path { path in
                    path.move(to: CGPoint(x: size * 0.18, y: size * 0.44))
                    path.addLine(to: CGPoint(x: size * 0.27, y: size * 0.52))
                    path.addLine(to: CGPoint(x: size * 0.18, y: size * 0.60))
                }
                .stroke(tint, style: StrokeStyle(lineWidth: stroke, lineCap: .round, lineJoin: .round))

                Path { path in
                    path.move(to: CGPoint(x: size * 0.34, y: size * 0.61))
                    path.addLine(to: CGPoint(x: size * 0.50, y: size * 0.61))
                }
                .stroke(tint.opacity(0.82), style: StrokeStyle(lineWidth: stroke, lineCap: .round))

                SignalArc(startAngle: .degrees(-50), endAngle: .degrees(42))
                    .stroke(tint.opacity(isActive ? 0.95 : 0.62), style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                    .frame(width: size * 0.34, height: size * 0.34)
                    .position(x: size * 0.78, y: size * 0.39)

                SignalArc(startAngle: .degrees(-50), endAngle: .degrees(42))
                    .stroke(tint.opacity(isActive ? 0.72 : 0.42), style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                    .frame(width: size * 0.54, height: size * 0.54)
                    .position(x: size * 0.78, y: size * 0.39)
            }
            .frame(width: size, height: size)
        }
    }
}

private struct SignalArc: Shape {
    let startAngle: Angle
    let endAngle: Angle

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addArc(
            center: CGPoint(x: rect.minX, y: rect.maxY),
            radius: min(rect.width, rect.height),
            startAngle: startAngle,
            endAngle: endAngle,
            clockwise: false
        )
        return path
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
