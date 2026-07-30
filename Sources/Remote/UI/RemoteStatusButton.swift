import AppKit
import SwiftUI

enum RemoteStatusPresentation {
    static func showsTitlebarButton(remoteShow: Bool) -> Bool { remoteShow }

    /// Short state word shown as the popover header. The actual error
    /// message (when present) lives on `reason(for:)` so the header and
    /// the body never duplicate text.
    static func title(for state: RemoteConnectionState) -> String {
        switch state {
        case .unregistered:    String(localized: "remote.status.title.unregistered")
        case .disabled:        String(localized: "remote.status.title.disabled")
        case .connecting:      String(localized: "remote.status.title.connecting")
        case .connected:       String(localized: "remote.status.title.connected")
        case .disconnecting:   String(localized: "remote.status.title.disconnecting")
        case .error:           String(localized: "remote.status.title.disconnected")
        case .reconnecting:    String(localized: "remote.status.title.reconnecting")
        case .revoked:         String(localized: "remote.status.title.revoked")
        case .deviceRemoved:   String(localized: "remote.status.title.deviceRemoved")
        case .rateLimited:     String(localized: "remote.status.title.rateLimited")
        case .versionMismatch: String(localized: "remote.status.title.versionMismatch")
        }
    }

    /// Contextual reason / explanation surfaced under the header. Returns
    /// nil when the state speaks for itself (the title alone is enough).
    static func reason(for state: RemoteConnectionState) -> String? {
        switch state {
        case .unregistered:
            return String(localized: "remote.status.reason.unregistered")
        case .disabled:
            return nil
        case .connecting:
            return String(localized: "remote.status.reason.connecting")
        case .connected:
            return nil
        case .disconnecting:
            return String(localized: "remote.status.reason.disconnecting")
        case .error(let message):
            return message
        case .reconnecting:
            return String(localized: "remote.status.reason.reconnecting")
        case .revoked:
            return String(localized: "remote.status.reason.revoked")
        case .deviceRemoved:
            return String(localized: "remote.status.reason.deviceRemoved")
        case .rateLimited:
            return String(localized: "remote.status.reason.rateLimited")
        case .versionMismatch:
            return String(localized: "remote.status.reason.versionMismatch")
        }
    }

    /// Primary action surfaced in the popover, when the state has one.
    /// `register` opens Settings → Remote. `retry` cycles `setEnabled` off and on.
    enum PrimaryAction { case register, retry, rePair, openAbout }

    static func primaryAction(for state: RemoteConnectionState) -> (label: String, kind: PrimaryAction)? {
        switch state {
        case .unregistered:
            return (String(localized: "remote.action.register"), .register)
        case .error:
            return (String(localized: "remote.action.retry"), .retry)
        case .revoked:
            return (String(localized: "remote.action.rePair"), .rePair)
        case .deviceRemoved:
            return (String(localized: "remote.action.registerAgain"), .register)
        case .versionMismatch:
            return (String(localized: "remote.action.openAbout"), .openAbout)
        case .disabled, .connecting, .connected, .disconnecting,
             .reconnecting, .rateLimited:
            return nil
        }
    }

    /// Used by the titlebar button's accessibility — combines title +
    /// session / pending counts so VoiceOver gets the full picture
    /// without opening the popover.
    static func subtitle(for snapshot: RemoteControllerSnapshot) -> String {
        let sessions = count(
            snapshot.aiSessionCount,
            singular: String(localized: "remote.subtitle.aiSession"),
            pluralFormat: String(localized: "remote.subtitle.aiSessions")
        )
        let pending = count(
            snapshot.pendingPairingRequests.count,
            singular: String(localized: "remote.subtitle.pendingApproval"),
            pluralFormat: String(localized: "remote.subtitle.pendingApprovals")
        )
        if snapshot.pendingPairingRequests.isEmpty {
            switch snapshot.connectionState {
            case .unregistered:
                return String(localized: "remote.subtitle.register")
            case .disabled:
                return String(localized: "remote.subtitle.off")
            case .connected where snapshot.aiSessionCount > 0:
                return sessions
            case .connected:
                return snapshot.connectedDeviceNames.isEmpty
                    ? String(localized: "remote.subtitle.noPhones")
                    : count(
                        snapshot.connectedDeviceNames.count,
                        singular: String(localized: "remote.subtitle.phone"),
                        pluralFormat: String(localized: "remote.subtitle.phones")
                    )
            case .error(let message):
                return message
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
        case .connecting, .disconnecting, .reconnecting, .rateLimited, .versionMismatch:
            Palette.warning
        case .error, .revoked, .deviceRemoved:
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
        case .connecting, .disconnecting, .reconnecting, .rateLimited, .versionMismatch:
            Palette.warning
        case .error, .revoked, .deviceRemoved:
            Palette.alertRed
        case .unregistered, .disabled:
            Palette.subtleText
        }
    }

    private static func count(
        _ value: Int,
        singular: String,
        pluralFormat: String
    ) -> String {
        value == 1
            ? "1 \(singular)"
            : String(format: pluralFormat, locale: Locale.current, value)
    }
}

enum RemoteStatusButtonLayout {
    static let detailedHorizontalPadding: CGFloat = 5
    static let detailedIconSize: CGFloat = 22
    static let detailedIconTextSpacing: CGFloat = 4
    static let detailedTitleFontSize: CGFloat = 10.5

    static func availableDetailedTextWidth(cardWidth: CGFloat) -> CGFloat {
        max(
            0,
            cardWidth
                - 2 * detailedHorizontalPadding
                - detailedIconSize
                - detailedIconTextSpacing
        )
    }
}

struct RemoteStatusButton: View {
    @ObservedObject var controller: RemoteController
    let isCompact: Bool
    let isPresented: Bool
    let action: () -> Void
    @State private var isHovered = false

    init(
        controller: RemoteController,
        isCompact: Bool,
        isPresented: Bool,
        action: @escaping () -> Void
    ) {
        self.controller = controller
        self.isCompact = isCompact
        self.isPresented = isPresented
        self.action = action
    }

    var body: some View {
        let snapshot = controller.snapshot
        Button(action: action) {
            if isCompact {
                statusIcon(snapshot)
            } else {
                HStack(spacing: RemoteStatusButtonLayout.detailedIconTextSpacing) {
                    statusIcon(
                        snapshot,
                        boxSize: RemoteStatusButtonLayout.detailedIconSize
                    )
                    Text("Remote")
                        .font(.system(
                            size: RemoteStatusButtonLayout.detailedTitleFontSize,
                            weight: .medium
                        ))
                        .foregroundColor(Palette.foreground)
                        .lineLimit(1)
                        .allowsTightening(true)
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                }
                .padding(
                    .horizontal,
                    RemoteStatusButtonLayout.detailedHorizontalPadding
                )
                .frame(height: 36)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(
                            isHovered || isPresented ? 0.055 : 0.025
                        ))
                )
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(RemoteStatusPresentation.title(for: snapshot.connectionState))
        .accessibilityLabel(RemoteStatusPresentation.title(for: snapshot.connectionState))
        .accessibilityValue(RemoteStatusPresentation.subtitle(for: snapshot))
        .accessibilityHint(String(localized: "remote.titlebar.a11y.hint"))
    }

    private func statusIcon(
        _ snapshot: RemoteControllerSnapshot,
        boxSize: CGFloat = 28
    ) -> some View {
        ZStack {
            PhoneTerminalIcon(
                tint: RemoteStatusPresentation.titlebarTint(
                    for: snapshot.connectionState
                ),
                isActive: snapshot.connectionState == .connected
            )
            .frame(width: 15, height: 15)
            .frame(width: boxSize, height: boxSize)

            if let badgeColor = badgeTint(for: snapshot) {
                Circle()
                    .fill(badgeColor)
                    .overlay(
                        Circle()
                            .stroke(Palette.background.opacity(0.95), lineWidth: 1)
                    )
                    .frame(width: 6, height: 6)
                    .frame(width: boxSize, height: boxSize, alignment: .topTrailing)
                    .offset(x: -1, y: 1)
            }

            if showsProgress(for: snapshot.connectionState) {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.42)
                    .tint(Palette.warning)
                    .frame(width: 8, height: 8)
                    .frame(width: boxSize, height: boxSize, alignment: .bottomTrailing)
                    .offset(x: -1, y: -1)
            }
        }
        .contentShape(Rectangle())
        .opacity((isHovered || isPresented) ? 0.96 : 0.66)
    }

    private func showsProgress(for state: RemoteConnectionState) -> Bool {
        switch state {
        case .connecting, .disconnecting, .reconnecting:
            true
        case .connected, .disabled, .unregistered, .error,
             .revoked, .deviceRemoved, .rateLimited, .versionMismatch:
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

private struct PhoneTerminalIcon: View {
    let tint: Color
    let isActive: Bool

    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            let stroke = max(1, size / 15)
            let thinStroke = max(0.7, size / 22)
            let activeOpacity: Double = isActive ? 0.95 : 0.72

            ZStack {
                // Phone outline
                RoundedRectangle(cornerRadius: size * 0.083, style: .continuous)
                    .stroke(tint.opacity(activeOpacity), lineWidth: stroke)
                    .frame(width: size * 0.417, height: size * 0.708)
                    .position(x: size * 0.500, y: size * 0.500)

                // Speaker hint at top
                Path { path in
                    path.move(to: CGPoint(x: size * 0.438, y: size * 0.229))
                    path.addLine(to: CGPoint(x: size * 0.563, y: size * 0.229))
                }
                .stroke(tint.opacity(0.55),
                        style: StrokeStyle(lineWidth: thinStroke, lineCap: .round))

                // Prompt chevron `>`
                Path { path in
                    path.move(to: CGPoint(x: size * 0.392, y: size * 0.417))
                    path.addLine(to: CGPoint(x: size * 0.475, y: size * 0.500))
                    path.addLine(to: CGPoint(x: size * 0.392, y: size * 0.583))
                }
                .stroke(tint.opacity(activeOpacity),
                        style: StrokeStyle(lineWidth: stroke, lineCap: .round, lineJoin: .round))

                // Cursor underscore `_`
                Path { path in
                    path.move(to: CGPoint(x: size * 0.525, y: size * 0.583))
                    path.addLine(to: CGPoint(x: size * 0.613, y: size * 0.583))
                }
                .stroke(tint.opacity(activeOpacity),
                        style: StrokeStyle(lineWidth: stroke, lineCap: .round))
            }
            .frame(width: size, height: size)
        }
    }
}

struct RemoteStatusPopover: View {
    @ObservedObject var controller: RemoteController

    /// 1Hz tick to drive the reconnect countdown without busy-spinning the
    /// whole popover. Idle when the popover is closed; SwiftUI cancels the
    /// timer when the view leaves the hierarchy.
    private let countdownTick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    @State private var now: Date = Date()

    private var snapshot: RemoteControllerSnapshot { controller.snapshot }
    private var state: RemoteConnectionState { snapshot.connectionState }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            keepAliveRow
            // Symmetric breathing room below the keepAlive divider —
            // each body case already supplies .padding(.bottom, 14), and
            // without this the next section ("已连接手机" etc.) butts up
            // against the divider while the row above it has 10 + 9pt.
            body(for: state)
                .padding(.top, 14)
        }
        .frame(width: 320, alignment: .leading)
        // No background here: the popover shell (SidebarStatusPopoverShell)
        // supplies the Liquid Glass surface; an opaque fill would hide it.
        .onReceive(countdownTick) { tick in
            now = tick
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(RemoteStatusPresentation.tint(for: state))
                .frame(width: 7, height: 7)
                .shadow(color: RemoteStatusPresentation.tint(for: state).opacity(0.6),
                        radius: 2.5)
            Text(RemoteStatusPresentation.title(for: state))
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
            Spacer()
            NustoToggle(
                isOn: Binding(
                    get: { toggleValue },
                    set: { controller.setEnabled($0) }
                ),
                disabled: state == .unregistered
            )
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    // MARK: - Keep-alive row (between header and body)

    private var keepAliveRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "remote.popover.keepAlive.label"))
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
                Text(String(localized: "remote.popover.keepAlive.helper"))
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            }
            Spacer()
            NustoToggle(
                isOn: Binding(
                    get: { snapshot.keepAlive },
                    set: { controller.setKeepAlive($0) }
                ),
                disabled: false
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Color.white.opacity(0.025))
        .overlay(Rectangle().fill(Color.white.opacity(0.05)).frame(height: 0.5),
                 alignment: .top)
        .overlay(Rectangle().fill(Color.white.opacity(0.05)).frame(height: 0.5),
                 alignment: .bottom)
    }

    // MARK: - Body switch

    @ViewBuilder
    private func body(for state: RemoteConnectionState) -> some View {
        switch state {
        case .connected:
            connectedBody
        case .error:
            errorBody
        case .unregistered:
            unregisteredBody
        case .connecting, .disconnecting:
            transitionBody
        case .disabled:
            EmptyView().padding(.bottom, 6)
        case .reconnecting(let attempt, let nextRetryAt):
            reconnectingBody(attempt: attempt, nextRetryAt: nextRetryAt)
        case .revoked:
            revokedBody
        case .deviceRemoved:
            deviceRemovedBody
        case .rateLimited(let until):
            rateLimitedBody(until: until)
        case .versionMismatch:
            versionMismatchBody
        }
    }

    // MARK: - Connected (phones + optional pending)

    private var connectedBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !snapshot.connectedDeviceNames.isEmpty {
                phonesSection
            }
            if !snapshot.pendingPairingRequests.isEmpty {
                pendingApprovalsSection
            }
            if snapshot.connectedDeviceNames.isEmpty && snapshot.pendingPairingRequests.isEmpty {
                Text(String(localized: "remote.connected.noPhones"))
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    private var phonesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(format: String(localized: "remote.popover.phones"),
                        snapshot.connectedDeviceNames.count))
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.cyan)
                .tracking(LetterSpacing.sectionLabel)

            ForEach(snapshot.connectedDeviceNames, id: \.self) { name in
                HStack(spacing: 8) {
                    Circle()
                        .fill(Palette.cyan)
                        .frame(width: 6, height: 6)
                    Text(name)
                        .font(Typography.body)
                        .foregroundColor(Palette.foreground)
                }
            }

            if snapshot.aiSessionCount > 0 {
                Text(snapshot.aiSessionCount == 1
                     ? String(localized: "remote.popover.session.one")
                     : String(format: String(localized: "remote.popover.session.many"),
                              snapshot.aiSessionCount))
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
                    .padding(.top, 2)
            }
        }
    }

    private var pendingApprovalsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "remote.popover.pending"))
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.warning)
                .tracking(LetterSpacing.sectionLabel)

            ForEach(snapshot.pendingPairingRequests) { request in
                VStack(alignment: .leading, spacing: 4) {
                    Text(request.displayName)
                        .font(Typography.body)
                        .foregroundColor(Palette.foreground)
                    Text(request.userAgent)
                        .font(Typography.tag)
                        .foregroundColor(Palette.subtleText)
                    HStack(spacing: 8) {
                        ctaButton(String(localized: "remote.popover.approve"),
                                  tint: Palette.cyan) {
                            Task { await controller.approve(request) }
                        }
                        ctaButton(String(localized: "remote.popover.reject"),
                                  tint: Palette.subtleText) {
                            Task { await controller.reject(request) }
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
    }

    // MARK: - Error (red reason block + retry CTA)

    private var errorBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            reasonBlock(
                message: RemoteStatusPresentation.reason(for: state) ?? "",
                tint: Palette.alertRed
            )
            if let action = RemoteStatusPresentation.primaryAction(for: state) {
                primaryButton(action: action)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    // MARK: - Reconnecting (yellow inline banner with countdown)

    @ViewBuilder
    private func reconnectingBody(attempt: Int, nextRetryAt: Date) -> some View {
        let remaining = nextRetryAt.timeIntervalSince(now)
        let paused = nextRetryAt == .distantFuture
        let secs = max(0, Int(remaining.rounded(.up)))

        HStack(alignment: .top, spacing: 10) {
            ProgressView()
                .controlSize(.mini)
                .tint(Palette.warning)
            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "remote.popover.reconnecting.text"))
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
                if paused {
                    Text(String(localized: "remote.popover.reconnecting.paused"))
                        .font(Typography.tag)
                        .foregroundColor(Palette.warning)
                } else {
                    Text(String(
                        format: String(localized: "remote.popover.reconnecting.attempt"),
                        secs,
                        max(1, attempt)
                    ))
                    .font(Typography.tag)
                    .foregroundColor(Palette.warning)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(Palette.warning.opacity(0.06))
        )
        .overlay(alignment: .leading) {
            Rectangle().fill(Palette.warning).frame(width: 2)
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    // MARK: - Revoked (red panel + Re-pair CTA)

    private var revokedBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            reasonBlock(
                message: String(localized: "remote.popover.revoked.body"),
                tint: Palette.alertRed
            )
            ctaButton(
                String(localized: "remote.popover.revoked.cta"),
                tint: Palette.cyan,
                fullWidth: true
            ) {
                controller.forget()
                openSettings(pane: .remote)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    // MARK: - Device removed (red panel + Register again CTA)

    private var deviceRemovedBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            reasonBlock(
                message: String(localized: "remote.popover.deviceRemoved.body"),
                tint: Palette.alertRed
            )
            ctaButton(
                String(localized: "remote.popover.deviceRemoved.cta"),
                tint: Palette.cyan,
                fullWidth: true
            ) {
                openSettings(pane: .remote)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    // MARK: - Rate limited (warning panel with absolute remaining time)

    @ViewBuilder
    private func rateLimitedBody(until: Date) -> some View {
        let remaining = max(0, until.timeIntervalSince(now))
        HStack(alignment: .top, spacing: 10) {
            Text("⚠")
                .font(Typography.body)
                .foregroundColor(Palette.warning)
            Text(String(
                format: String(localized: "remote.popover.rateLimited.text"),
                Self.formatDuration(remaining)
            ))
            .font(Typography.body)
            .foregroundColor(Palette.foreground)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(Palette.warning.opacity(0.06))
        )
        .overlay(alignment: .leading) {
            Rectangle().fill(Palette.warning).frame(width: 2)
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    // MARK: - Version mismatch (warning panel + Open About CTA)

    private var versionMismatchBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            reasonBlock(
                message: String(localized: "remote.popover.versionMismatch.body"),
                tint: Palette.warning
            )
            ctaButton(
                String(localized: "remote.popover.versionMismatch.cta"),
                tint: Palette.cyan,
                fullWidth: true
            ) {
                openSettings(pane: .about)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    private func reasonBlock(message: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("⚠")
                .font(Typography.body)
                .foregroundColor(tint)
            Text(message)
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(tint.opacity(0.06))
        )
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(tint)
                .frame(width: 2)
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        let m = total / 60
        let s = total % 60
        if m > 0 {
            return "\(m)m \(s)s"
        }
        return "\(s)s"
    }

    // MARK: - Unregistered (one-liner + register CTA)

    private var unregisteredBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let reason = RemoteStatusPresentation.reason(for: state) {
                Text(reason)
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let action = RemoteStatusPresentation.primaryAction(for: state) {
                primaryButton(action: action)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    // MARK: - Transitional (connecting / disconnecting): one-liner only

    private var transitionBody: some View {
        Group {
            if let reason = RemoteStatusPresentation.reason(for: state) {
                Text(reason)
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
            }
        }
    }

    // MARK: - Primary CTAs

    private func primaryButton(action: (label: String, kind: RemoteStatusPresentation.PrimaryAction)) -> some View {
        ctaButton(action.label, tint: Palette.cyan, fullWidth: true) {
            switch action.kind {
            case .register:
                openSettings(pane: .remote)
            case .retry:
                retryConnection()
            case .rePair:
                controller.forget()
                openSettings(pane: .remote)
            case .openAbout:
                openSettings(pane: .about)
            }
        }
    }

    private func ctaButton(_ label: String,
                           tint: Color,
                           fullWidth: Bool = false,
                           onTap: @escaping () -> Void) -> some View {
        Button(action: onTap) {
            Text(label.uppercased())
                .font(Typography.tag)
                .tracking(LetterSpacing.tag)
                .foregroundColor(tint)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .padding(.vertical, 7)
                .padding(.horizontal, 14)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(tint.opacity(0.7), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func retryConnection() {
        controller.setEnabled(false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            controller.setEnabled(true)
        }
    }

    private func openSettings(pane: SettingsPane) {
        // macOS 26 blocks the legacy selector path; route via the
        // AppKit-managed Settings window.
        SettingsDeepLink.pendingPane = pane
        SettingsWindowController.shared.show()
        NotificationCenter.default.post(
            name: .nustoOpenSettingsPane,
            object: pane
        )
    }

    private var toggleValue: Bool {
        switch state {
        case .unregistered, .disabled, .revoked, .deviceRemoved:
            false
        case .connecting, .connected, .disconnecting, .error,
             .reconnecting, .rateLimited, .versionMismatch:
            true
        }
    }
}
