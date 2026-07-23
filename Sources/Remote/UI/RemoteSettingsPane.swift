import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

struct RemoteSettingsPane: View {
    @EnvironmentObject var appModel: AppModel
    let openAbout: () -> Void

    @State private var deviceLabel = Host.current().localizedName ?? "nusto Mac"
    @State private var isRegistering = false
    @State private var registrationError: String?
    @State private var approvalRequestInFlightID: String?
    @State private var approvalActionInFlight: ApprovalAction?
    @State private var showPairingDetails = false

    private enum ApprovalAction: Equatable {
        case approve, reject
    }

    init(openAbout: @escaping () -> Void = {}) {
        self.openAbout = openAbout
    }

    var body: some View {
        SettingsPaneShell(
            title: String(localized: "settings.remote.title"),
            subtitle: String(localized: "settings.remote.subtitle")
        ) {
            if !appModel.settings.remote.isRegistered {
                registrationCard
            } else {
                approvalsCard
                connectionCard
                controlCards
                pairingCard
                dangerZone
            }
        }
        .onChange(of: appModel.remote.snapshot.pendingPairingRequests.map(\.id)) { requestIDs in
            if !requestIDs.isEmpty {
                showPairingDetails = false
            }
        }
    }

    private var registrationCard: some View {
        SettingsRowCard(label: String(localized: "settings.remote.register.label")) {
            VStack(alignment: .leading, spacing: 12) {
                Text(ServerConfiguration.remoteServerBaseURL(remoteSettings: appModel.settings.remote))
                    .font(.system(.body, design: .monospaced))
                    .foregroundColor(SettingsGlass.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                #if DEBUG
                Toggle(String(format: String(localized: "settings.remote.register.debugServer"),
                              debugServerURLDisplay), isOn: Binding(
                    get: { appModel.settings.remote.useDebugServer },
                    set: { appModel.settings.remote.useDebugServer = $0 }
                ))
                #endif
                TextField(String(localized: "settings.remote.register.deviceLabel"), text: $deviceLabel)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .settingsInsetSurface()
                Button {
                    Task { await register() }
                } label: {
                    HStack(spacing: 7) {
                        if isRegistering {
                            ProgressView().controlSize(.small)
                        }
                        Text(isRegistering
                             ? String(localized: "settings.remote.register.registering")
                             : String(localized: "settings.remote.register.button"))
                    }
                }
                .buttonStyle(SettingsActionButtonStyle(kind: .primary))
                .disabled(isRegistering || deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let registrationError {
                    Text(registrationError)
                        .font(Typography.tag)
                        .foregroundColor(Palette.alertRed)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private var approvalsCard: some View {
        let requests = appModel.remote.snapshot.pendingPairingRequests
        if !requests.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "iphone.and.arrow.forward")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Palette.warning)
                        .frame(width: 36, height: 36)
                        .background(Palette.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11)
                                .strokeBorder(Palette.warning.opacity(0.24), lineWidth: 1)
                        )
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(localized: "settings.remote.approvals.label"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Palette.foreground)
                        Text(RemoteStatusPresentation.subtitle(for: appModel.remote.snapshot))
                            .font(Typography.tag)
                            .foregroundColor(SettingsGlass.secondaryText)
                    }
                }

                ForEach(Array(requests.enumerated()), id: \.element.id) { index, request in
                    if index > 0 {
                        Rectangle()
                            .fill(Color.white.opacity(0.07))
                            .frame(height: 1)
                    }
                    approvalRequestRow(request)
                }
            }
            .padding(17)
            .settingsGlassSurface(tint: Palette.warning.opacity(0.10))
        }
    }

    private func approvalRequestRow(_ request: RemotePairingRequest) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
                approvalRequestDetails(request)
                Spacer(minLength: 12)
                approvalButtons(request)
            }
            VStack(alignment: .leading, spacing: 12) {
                approvalRequestDetails(request)
                approvalButtons(request)
            }
        }
    }

    private func approvalRequestDetails(_ request: RemotePairingRequest) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(request.displayName)
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
                .lineLimit(2)
            HStack(spacing: 6) {
                Text(request.userAgent)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .help(request.userAgent)
                Text("·")
                Text(request.requestedAt, style: .relative)
            }
            .font(Typography.tag)
            .foregroundColor(SettingsGlass.secondaryText)
        }
    }

    private func approvalButtons(_ request: RemotePairingRequest) -> some View {
        HStack(spacing: 8) {
            Button {
                perform(.reject, request: request)
            } label: {
                approvalButtonLabel(
                    String(localized: "settings.remote.approvals.reject"),
                    action: .reject,
                    requestID: request.id
                )
            }
            .buttonStyle(SettingsActionButtonStyle(kind: .danger))

            Button {
                perform(.approve, request: request)
            } label: {
                approvalButtonLabel(
                    String(localized: "settings.remote.approvals.approve"),
                    action: .approve,
                    requestID: request.id
                )
            }
            .buttonStyle(SettingsActionButtonStyle(kind: .primary))
        }
        .disabled(approvalRequestInFlightID != nil)
    }

    @ViewBuilder
    private func approvalButtonLabel(
        _ label: String,
        action: ApprovalAction,
        requestID: String
    ) -> some View {
        HStack(spacing: 6) {
            if approvalRequestInFlightID == requestID,
               approvalActionInFlight == action {
                ProgressView().controlSize(.small)
            }
            Text(label)
        }
    }

    private var titlebarCard: some View {
        SettingsRowCard(
            label: String(localized: "settings.remote.titlebar.label"),
            content: {
                Text(String(localized: "settings.remote.titlebar.hint"))
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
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
        .frame(maxWidth: .infinity)
    }

    private var connectionCard: some View {
        SettingsRowCard(
            label: String(localized: "settings.remote.connection.label"),
            content: {
                VStack(alignment: .leading, spacing: 9) {
                    if let reason = RemoteStatusPresentation.reason(
                        for: appModel.remote.snapshot.connectionState
                    ) {
                        Text(reason)
                            .font(Typography.tag)
                            .foregroundColor(SettingsGlass.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(ServerConfiguration.remoteServerBaseURL(remoteSettings: appModel.settings.remote))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(SettingsGlass.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let action = RemoteStatusPresentation.primaryAction(
                        for: appModel.remote.snapshot.connectionState
                    ) {
                        Button(action.label) {
                            performStatusAction(action.kind)
                        }
                        .buttonStyle(SettingsActionButtonStyle(kind: .primary))
                    }
                }
            },
            trailing: {
                HStack(spacing: 10) {
                    statusPill
                    Toggle("", isOn: Binding(
                        get: { appModel.settings.remote.enabled },
                        set: { appModel.remote.setEnabled($0) }
                    ))
                    .labelsHidden()
                    .accessibilityLabel(String(localized: "settings.remote.connection.toggle"))
                }
            }
        )
    }

    private var statusPill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)
                .shadow(color: statusColor.opacity(0.65), radius: 5)
            Text(RemoteStatusPresentation.title(for: appModel.remote.snapshot.connectionState))
                .lineLimit(1)
        }
        .font(.system(size: 10, weight: .semibold, design: .monospaced))
        .foregroundColor(statusColor)
        .padding(.horizontal, 9)
        .frame(minHeight: 26)
        .background(statusColor.opacity(0.08), in: Capsule())
        .overlay(Capsule().strokeBorder(statusColor.opacity(0.22), lineWidth: 1))
    }

    private var controlCards: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                titlebarCard
                keepAliveCard
            }
            VStack(spacing: 12) {
                titlebarCard
                keepAliveCard
            }
        }
    }

    private var keepAliveCard: some View {
        SettingsRowCard(
            label: String(localized: "remote.popover.keepAlive.label"),
            content: {
                Text(String(localized: "remote.popover.keepAlive.helper"))
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
            },
            trailing: {
                Toggle("", isOn: Binding(
                    get: { appModel.settings.remote.keepAlive },
                    set: { appModel.remote.setKeepAlive($0) }
                ))
                .labelsHidden()
            }
        )
        .frame(maxWidth: .infinity)
    }

    private var pairingCard: some View {
        SettingsRowCard(label: String(localized: "settings.remote.pairing.label")) {
            VStack(alignment: .leading, spacing: 12) {
                if let challenge = appModel.remote.snapshot.pairingChallenge {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        pairingChallengeContent(challenge, now: context.date)
                    }
                } else {
                    Button(String(localized: "settings.remote.pairing.generate")) {
                        Task { await appModel.remote.createPairingChallenge() }
                    }
                    .buttonStyle(SettingsActionButtonStyle(kind: .primary))
                    .disabled(!canGeneratePairing)
                }
            }
        }
    }

    @ViewBuilder
    private func pairingChallengeContent(
        _ challenge: RemotePairingChallenge,
        now: Date
    ) -> some View {
        if now >= challenge.expiresAt {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "clock.badge.exclamationmark")
                    .foregroundColor(Palette.warning)
                Text(String(localized: "settings.remote.pairing.expired"))
                    .font(Typography.body)
                    .foregroundColor(Palette.warning)
                Spacer()
                Button(String(localized: "settings.remote.pairing.generate")) {
                    Task { await appModel.remote.createPairingChallenge() }
                }
                .buttonStyle(SettingsActionButtonStyle(kind: .primary))
                .disabled(!canGeneratePairing)
            }
        } else if !appModel.remote.snapshot.pendingPairingRequests.isEmpty,
                  !showPairingDetails {
            HStack(spacing: 12) {
                Image(systemName: "qrcode")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(Palette.cyan)
                    .frame(width: 38, height: 38)
                    .background(Palette.cyan.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text(challenge.pairingCode)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundColor(Palette.foreground)
                    Text(String(localized: "settings.remote.pairing.requestReceived"))
                        .font(Typography.tag)
                        .foregroundColor(SettingsGlass.secondaryText)
                }
                Spacer()
                Button(String(localized: "settings.remote.pairing.showQr")) {
                    showPairingDetails = true
                }
                .buttonStyle(SettingsActionButtonStyle(kind: .secondary))
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    qrCode(for: challenge)
                    pairingDetails(for: challenge)
                    Spacer(minLength: 8)
                    if !appModel.remote.snapshot.pendingPairingRequests.isEmpty {
                        hideQRCodeButton
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        qrCode(for: challenge)
                        pairingDetails(for: challenge)
                    }
                    if !appModel.remote.snapshot.pendingPairingRequests.isEmpty {
                        hideQRCodeButton
                    }
                }
            }
        }
    }

    private func qrCode(for challenge: RemotePairingChallenge) -> some View {
        QRCodeView(text: challenge.pairingURL.absoluteString)
            .frame(width: 112, height: 112)
            .padding(8)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.24), radius: 14, y: 8)
            .accessibilityLabel(String(localized: "settings.remote.pairing.label"))
    }

    private func pairingDetails(for challenge: RemotePairingChallenge) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(String(localized: "settings.remote.pairing.code"))
                .font(Typography.tag)
                .foregroundColor(SettingsGlass.secondaryText)
            Text(challenge.pairingCode)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundColor(Palette.foreground)
                .textSelection(.enabled)
            HStack(spacing: 4) {
                Text(String(localized: "settings.remote.pairing.expires"))
                Text(challenge.expiresAt, style: .relative)
            }
            .font(Typography.tag)
            .foregroundColor(SettingsGlass.secondaryText)
            Button(String(localized: "settings.remote.pairing.copyUrl")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(
                    challenge.pairingURL.absoluteString,
                    forType: .string
                )
            }
            .buttonStyle(SettingsActionButtonStyle(kind: .secondary))
        }
    }

    private var hideQRCodeButton: some View {
        Button(String(localized: "settings.remote.pairing.hideQr")) {
            showPairingDetails = false
        }
        .buttonStyle(SettingsActionButtonStyle(kind: .secondary))
    }

    private var dangerZone: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "settings.remote.danger.label").uppercased())
                        .font(Typography.tag)
                        .tracking(LetterSpacing.sectionLabel)
                        .foregroundColor(Palette.alertRed.opacity(0.82))
                    Text(String(localized: "settings.remote.danger.hint"))
                        .font(Typography.tag)
                        .foregroundColor(SettingsGlass.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(String(localized: "settings.remote.forget.button")) {
                    confirmForget()
                }
                .buttonStyle(SettingsActionButtonStyle(kind: .danger))
            }
        }
        .padding(15)
        .settingsGlassSurface(tint: Palette.alertRed.opacity(0.06))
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

    private var statusColor: Color {
        switch appModel.remote.snapshot.connectionState {
        case .unregistered, .disabled:
            SettingsGlass.secondaryText
        default:
            RemoteStatusPresentation.tint(for: appModel.remote.snapshot.connectionState)
        }
    }

    private func perform(_ action: ApprovalAction, request: RemotePairingRequest) {
        guard approvalRequestInFlightID == nil else { return }
        approvalRequestInFlightID = request.id
        approvalActionInFlight = action
        Task { @MainActor in
            switch action {
            case .approve:
                await appModel.remote.approve(request)
            case .reject:
                await appModel.remote.reject(request)
            }
            approvalRequestInFlightID = nil
            approvalActionInFlight = nil
        }
    }

    private func performStatusAction(_ action: RemoteStatusPresentation.PrimaryAction) {
        switch action {
        case .register:
            break
        case .retry:
            appModel.remote.setEnabled(false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                appModel.remote.setEnabled(true)
            }
        case .rePair:
            appModel.remote.forget()
        case .openAbout:
            openAbout()
        }
    }

    private func confirmForget() {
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

    private func register() async {
        isRegistering = true
        registrationError = nil
        defer { isRegistering = false }
        do {
            try await appModel.remote.register(
                settings: appModel.settings.remote,
                deviceLabel: deviceLabel
            )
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
