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
        SettingsPaneShell(title: String(localized: "settings.remote.title")) {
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
        SettingsRowCard(label: String(localized: "settings.remote.register.label")) {
            VStack(alignment: .leading, spacing: 8) {
                Text(ServerConfiguration.remoteServerBaseURL(remoteSettings: appModel.settings.remote))
                    .font(.system(.body, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                #if DEBUG
                Toggle(String(format: String(localized: "settings.remote.register.debugServer"),
                              debugServerURLDisplay), isOn: Binding(
                    get: { appModel.settings.remote.useDebugServer },
                    set: { appModel.settings.remote.useDebugServer = $0 }
                ))
                #endif
                TextField(String(localized: "settings.remote.register.deviceLabel"), text: $deviceLabel)
                SecureField(String(localized: "settings.remote.register.inviteToken"), text: $inviteToken)
                Button(isRegistering
                       ? String(localized: "settings.remote.register.registering")
                       : String(localized: "settings.remote.register.button")) {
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
            label: String(localized: "settings.remote.titlebar.label"),
            content: {
                Text(String(localized: "settings.remote.titlebar.hint"))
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
        SettingsRowCard(label: String(localized: "settings.remote.connection.label")) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(String(localized: "settings.remote.connection.toggle"), isOn: Binding(
                    get: { appModel.settings.remote.enabled },
                    set: { appModel.remote.setEnabled($0) }
                ))
                Text(statusText)
                    .font(Typography.tag)
                    .foregroundColor(statusColor)
                Text(ServerConfiguration.remoteServerBaseURL(remoteSettings: appModel.settings.remote))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Palette.subtleText)
                Button(String(localized: "settings.remote.forget.button")) {
                    let alert = NSAlert()
                    alert.messageText = String(localized: "settings.remote.forget.alert.title")
                    alert.informativeText = String(
                        format: String(localized: "settings.remote.forget.alert.body"),
                        ServerConfiguration.remoteServerBaseURL(remoteSettings: appModel.settings.remote)
                    )
                    alert.addButton(withTitle: String(localized: "settings.remote.forget.alert.confirm"))
                    alert.addButton(withTitle: String(localized: "common.cancel"))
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
        SettingsRowCard(label: String(localized: "settings.remote.pairing.label")) {
            VStack(alignment: .leading, spacing: 10) {
                Button(String(localized: "settings.remote.pairing.generate")) {
                    Task { await appModel.remote.createPairingChallenge() }
                }
                .disabled(!canGeneratePairing)
                if let challenge = appModel.remote.snapshot.pairingChallenge {
                    HStack(alignment: .top, spacing: 12) {
                        QRCodeView(text: challenge.pairingURL.absoluteString)
                            .frame(width: 128, height: 128)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(String(localized: "settings.remote.pairing.code"))
                                .font(Typography.tag)
                                .foregroundColor(Palette.subtleText)
                            Text(challenge.pairingCode)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(Palette.foreground)
                            Button(String(localized: "settings.remote.pairing.copyUrl")) {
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
            SettingsRowCard(label: String(localized: "settings.remote.approvals.label")) {
                ForEach(appModel.remote.snapshot.pendingPairingRequests) { request in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(request.displayName)
                            .font(Typography.body)
                            .foregroundColor(Palette.foreground)
                        Text(request.userAgent)
                            .font(Typography.tag)
                            .foregroundColor(Palette.subtleText)
                        HStack {
                            Button(String(localized: "settings.remote.approvals.approve")) { Task { await appModel.remote.approve(request) } }
                            Button(String(localized: "settings.remote.approvals.reject")) { Task { await appModel.remote.reject(request) } }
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
        case .unregistered: String(localized: "settings.remote.status.notRegistered")
        case .disabled: String(localized: "settings.remote.status.disabled")
        case .connecting: String(localized: "settings.remote.status.connecting")
        case .connected: String(localized: "settings.remote.status.connected")
        case .disconnecting: String(localized: "settings.remote.status.disconnecting")
        case .error(let message): message
        case .reconnecting(let attempt, _): String(format: String(localized: "settings.remote.status.reconnecting"), attempt)
        case .revoked: String(localized: "settings.remote.status.revoked")
        case .deviceRemoved: String(localized: "settings.remote.status.deviceRemoved")
        case .rateLimited: String(localized: "settings.remote.status.rateLimited")
        case .versionMismatch: String(localized: "settings.remote.status.versionMismatch")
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
