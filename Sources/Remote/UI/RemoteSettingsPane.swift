import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

struct RemoteSettingsPane: View {
    @EnvironmentObject var appModel: AppModel
    @State private var inviteToken = ""
    @State private var deviceLabel = Host.current().localizedName ?? "nusto Mac"
    @State private var isRegistering = false
    @State private var registrationError: String?

    var body: some View {
        SettingsPaneShell(title: "Remote") {
            if appModel.settings.remote.macAccessToken?.isEmpty != false {
                registrationCard
            } else {
                titlebarCard
                connectionCard
                keepAliveCard
                pairingCard
                approvalsCard
            }
        }
    }

    private var registrationCard: some View {
        SettingsRowCard(label: "Register this Mac") {
            VStack(alignment: .leading, spacing: 8) {
                Text(ServerConfiguration.remoteServerBaseURL(remoteSettings: appModel.settings.remote))
                    .font(.system(.body, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                #if DEBUG
                Toggle("Use debug server (\(debugServerURLDisplay))", isOn: Binding(
                    get: { appModel.settings.remote.useDebugServer },
                    set: { appModel.settings.remote.useDebugServer = $0 }
                ))
                #endif
                TextField("Device label", text: $deviceLabel)
                SecureField("Invite token", text: $inviteToken)
                Button(isRegistering ? "Registering..." : "Register Mac") {
                    Task { await register() }
                }
                .disabled(isRegistering || inviteToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let registrationError {
                    Text(registrationError)
                        .font(Typography.tag)
                        .foregroundColor(Palette.alertRed)
                }
            }
            .textFieldStyle(.roundedBorder)
        }
    }

    private var titlebarCard: some View {
        SettingsRowCard(
            label: "Show in titlebar",
            content: {
                Text("Display the Remote icon next to Quota and Update. Auto-enabled on first registration.")
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            },
            trailing: {
                Toggle("", isOn: Binding(
                    get: { appModel.settings.remote.show },
                    set: { newValue in
                        appModel.settings.remote.show = newValue
                        appModel.saveState()
                    }
                ))
                .labelsHidden()
            }
        )
    }

    private var connectionCard: some View {
        SettingsRowCard(label: "Connection") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Remote enabled", isOn: Binding(
                    get: { appModel.settings.remote.enabled },
                    set: { appModel.remote.setEnabled($0) }
                ))
                Text(statusText)
                    .font(Typography.tag)
                    .foregroundColor(statusColor)
                Text(ServerConfiguration.remoteServerBaseURL(remoteSettings: appModel.settings.remote))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Palette.subtleText)
                Button("Forget this device") {
                    let alert = NSAlert()
                    alert.messageText = "Forget this Mac?"
                    alert.informativeText = "You'll need a new invite token to re-register against \(ServerConfiguration.remoteServerBaseURL(remoteSettings: appModel.settings.remote))."
                    alert.addButton(withTitle: "Forget")
                    alert.addButton(withTitle: "Cancel")
                    alert.alertStyle = .warning
                    if alert.runModal() == .alertFirstButtonReturn {
                        appModel.remote.forget()
                    }
                }
                .foregroundColor(Palette.alertRed)
            }
        }
    }

    private var keepAliveCard: some View {
        SettingsRowCard(
            label: String(localized: "remote.popover.keepAlive.label"),
            content: {
                Text(String(localized: "remote.popover.keepAlive.helper"))
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            },
            trailing: {
                Toggle("", isOn: Binding(
                    get: { appModel.settings.remote.keepAlive },
                    set: { appModel.remote.setKeepAlive($0) }
                ))
                .labelsHidden()
            }
        )
    }

    private var pairingCard: some View {
        SettingsRowCard(label: "Pair a phone") {
            VStack(alignment: .leading, spacing: 10) {
                Button("Generate pairing QR") {
                    Task { await appModel.remote.createPairingChallenge() }
                }
                .disabled(!canGeneratePairing)
                if let challenge = appModel.remote.snapshot.pairingChallenge {
                    HStack(alignment: .top, spacing: 12) {
                        QRCodeView(text: challenge.pairingURL.absoluteString)
                            .frame(width: 128, height: 128)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Pairing code")
                                .font(Typography.tag)
                                .foregroundColor(Palette.subtleText)
                            Text(challenge.pairingCode)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(Palette.foreground)
                            Button("Copy URL") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(challenge.pairingURL.absoluteString, forType: .string)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var approvalsCard: some View {
        if !appModel.remote.snapshot.pendingPairingRequests.isEmpty {
            SettingsRowCard(label: "Pending approval") {
                ForEach(appModel.remote.snapshot.pendingPairingRequests) { request in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(request.displayName)
                            .font(Typography.body)
                            .foregroundColor(Palette.foreground)
                        Text(request.userAgent)
                            .font(Typography.tag)
                            .foregroundColor(Palette.subtleText)
                        HStack {
                            Button("Approve") { Task { await appModel.remote.approve(request) } }
                            Button("Reject") { Task { await appModel.remote.reject(request) } }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    #if DEBUG
    private var debugServerURLDisplay: String {
        (Bundle.main.object(forInfoDictionaryKey: "NustoDebugServerBaseURL") as? String) ?? "http://localhost:3000"
    }
    #endif

    private var canGeneratePairing: Bool {
        switch appModel.remote.snapshot.connectionState {
        case .connected:
            true
        default:
            false
        }
    }

    private var statusText: String {
        switch appModel.remote.snapshot.connectionState {
        case .unregistered: "Not registered"
        case .disabled: "Remote is disabled"
        case .connecting: "Connecting..."
        case .connected: "Connected"
        case .disconnecting: "Disconnecting..."
        case .error(let message): message
        case .reconnecting(let attempt, _): "Reconnecting… (attempt \(attempt))"
        case .revoked: "Permission revoked"
        case .deviceRemoved: "Device removed"
        case .rateLimited: "Rate limited"
        case .versionMismatch: "Version mismatch"
        }
    }

    private var statusColor: Color {
        switch appModel.remote.snapshot.connectionState {
        case .connected:
            Palette.success
        case .error, .revoked, .deviceRemoved:
            Palette.alertRed
        case .connecting, .disconnecting, .reconnecting, .rateLimited, .versionMismatch:
            Palette.warning
        default:
            Palette.subtleText
        }
    }

    private func register() async {
        isRegistering = true
        registrationError = nil
        defer { isRegistering = false }
        do {
            try await appModel.remote.register(
                settings: appModel.settings.remote,
                inviteToken: inviteToken,
                deviceLabel: deviceLabel
            )
            inviteToken = ""
        } catch {
            registrationError = error.localizedDescription
            appModel.remote.setEnabled(false)
        }
    }
}

struct QRCodeView: View {
    let text: String

    var body: some View {
        if let image = makeImage() {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .background(Color.white)
        } else {
            Rectangle().fill(Palette.surface)
        }
    }

    private func makeImage() -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
