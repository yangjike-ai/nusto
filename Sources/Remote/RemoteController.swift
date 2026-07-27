import Combine
import Foundation

@MainActor
final class RemoteController: ObservableObject {
    @Published private(set) var snapshot: RemoteControllerSnapshot = .unregistered

    let sessionRegistry: RemoteSessionRegistry
    var onSettingsChange: ((SettingsModel.Remote) -> Void)?

    private let client: RemoteClientProtocol
    private let screenPublishMode: RemoteScreenPublishMode
    private let snapshotter: RemoteScreenSnapshotter
    private let metrics: RemotePublishMetrics
    private let pingIntervalNanoseconds: UInt64
    private let publishGate = RemotePublishGate()
    private lazy var inputRouter = RemoteInputRouter(sessionRegistry: sessionRegistry)
    private var settings: SettingsModel.Remote = .defaults
    private var websocket: (any RemoteWebSocket)?
    private var listenTask: Task<Void, Never>?
    private var publishTask: Task<Void, Never>?
    private var forcePublishTask: Task<Void, Never>?
    private var connectionGeneration: UInt64 = 0
    private var serverFeatures: Set<String> = []
    private var pendingQuota: RemoteQuotaSnapshot?
    private var pendingQuotaV2: RemoteQuotaSnapshotV2?
    private var lastSentQuota: RemoteQuotaSnapshot?
    private var lastSentQuotaV2: RemoteQuotaSnapshotV2?
    private let skillScanner: SkillScanner
    private var lastSentSkillList: RemoteSkillListReplace?
    #if DEBUG
    private(set) var receivedEventCountForTesting = 0
    private(set) var pingFailureCountForTesting = 0
    #endif

    // Keep-alive machinery
    private let pathObserver: NetworkPathObserver
    private let sleepObserver: SystemSleepObserver
    private var reconnectTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var retryAttempt: Int = 0
    private var observersWired: Bool = false
    private var cancellables: Set<AnyCancellable> = []

    init(
        client: RemoteClientProtocol = RemoteClient(),
        sessionRegistry: RemoteSessionRegistry = RemoteSessionRegistry(),
        screenPublishMode: RemoteScreenPublishMode = .plainScreenReplace,
        snapshotter: RemoteScreenSnapshotter = RemoteScreenSnapshotter(),
        metrics: RemotePublishMetrics = .shared,
        pathObserver: NetworkPathObserver = NetworkPathObserver(),
        sleepObserver: SystemSleepObserver = SystemSleepObserver(),
        pingIntervalNanoseconds: UInt64 = 30_000_000_000,
        skillScanner: SkillScanner = SkillScanner()
    ) {
        self.client = client
        self.sessionRegistry = sessionRegistry
        self.screenPublishMode = screenPublishMode
        self.snapshotter = snapshotter
        self.metrics = metrics
        self.pathObserver = pathObserver
        self.sleepObserver = sleepObserver
        self.pingIntervalNanoseconds = pingIntervalNanoseconds
        self.skillScanner = skillScanner
    }

    func apply(settings: SettingsModel.Remote) {
        self.settings = settings
        snapshot.keepAlive = settings.keepAlive
        wireObservers()
        if !settings.isRegistered {
            cancelReconnect()
            retryAttempt = 0
            clearEphemeralPairingState()
            stopConnection(state: .unregistered)
            return
        }
        if !settings.enabled {
            cancelReconnect()
            retryAttempt = 0
            clearEphemeralPairingState()
            stopConnection(state: .disabled)
            return
        }
        // If keep-alive is off but a reconnect was scheduled previously,
        // cancel it — user explicitly opted out.
        if !settings.keepAlive {
            cancelReconnect()
        }
        startConnection()
    }

    func setEnabled(_ enabled: Bool) {
        var next = settings
        next.enabled = enabled
        onSettingsChange?(next)
        apply(settings: next)
    }

    /// Toggle keep-alive without affecting `enabled`. Cancels any pending
    /// reconnect if turning off.
    func setKeepAlive(_ on: Bool) {
        var next = settings
        next.keepAlive = on
        onSettingsChange?(next)
        apply(settings: next)
    }

    func handleUnauthorized() {
        cancelReconnect()
        retryAttempt = 0
        var next = settings
        next.macDeviceId = nil
        next.macAccessToken = nil
        onSettingsChange?(next)
        apply(settings: next)
    }

    func forget() {
        cancelReconnect()
        retryAttempt = 0
        clearEphemeralPairingState()
        stopConnection(state: .unregistered)
        var next = settings
        next.macDeviceId = nil
        next.macAccessToken = nil
        next.enabled = false
        onSettingsChange?(next)
    }

    func register(settings: SettingsModel.Remote, deviceLabel: String) async throws {
        guard let baseURL = URL(string: ServerConfiguration.remoteServerBaseURL(remoteSettings: settings)) else {
            throw RemoteClientError.invalidBaseURL
        }
        let response = try await client.register(
            baseURL: baseURL,
            deviceLabel: deviceLabel
        )
        var next = settings
        next.deviceLabel = deviceLabel
        next.macDeviceId = response.macDeviceId
        next.macAccessToken = response.macAccessToken
        next.enabled = true
        next.show = true
        clearEphemeralPairingState()
        onSettingsChange?(next)
        apply(settings: next)
    }

    func createPairingChallenge() async {
        guard let baseURL = URL(string: ServerConfiguration.remoteServerBaseURL(remoteSettings: settings)),
              let token = settings.macAccessToken else { return }
        do {
            let response = try await client.createPairingChallenge(baseURL: baseURL, token: token)
            guard let url = URL(string: response.pairingUrl),
                  let expiresAt = Self.parseISO8601(response.expiresAt) else { return }
            snapshot.pairingChallenge = RemotePairingChallenge(
                challengeId: response.challengeId,
                pairingURL: url,
                expiresAt: expiresAt
            )
        } catch {
            snapshot.connectionState = .error(error.localizedDescription)
        }
    }

    func approve(_ request: RemotePairingRequest) async {
        guard let baseURL = URL(string: ServerConfiguration.remoteServerBaseURL(remoteSettings: settings)),
              let token = settings.macAccessToken else { return }
        do {
            _ = try await client.approvePairing(
                baseURL: baseURL,
                token: token,
                challengeId: request.challengeId,
                phoneDeviceId: request.phoneDeviceId,
                label: request.displayName
            )
            snapshot.pendingPairingRequests.removeAll { $0.id == request.id }
            if !snapshot.connectedDeviceNames.contains(request.displayName) {
                snapshot.connectedDeviceNames.append(request.displayName)
            }
        } catch {
            snapshot.connectionState = .error(error.localizedDescription)
        }
    }

    func reject(_ request: RemotePairingRequest) async {
        guard let baseURL = URL(string: ServerConfiguration.remoteServerBaseURL(remoteSettings: settings)),
              let token = settings.macAccessToken else { return }
        do {
            try await client.rejectPairing(baseURL: baseURL, token: token, challengeId: request.challengeId)
            snapshot.pendingPairingRequests.removeAll { $0.id == request.id }
        } catch {
            snapshot.connectionState = .error(error.localizedDescription)
        }
    }

    func updateQuota(
        snapshot: QuotaSnapshot,
        status: QuotaLoadStatus,
        freshness: QuotaFreshness,
        grokState: GrokBillingLoadState = .disabled
    ) {
        let remoteStatus: RemoteQuotaStatus
        switch status {
        case .available:
            remoteStatus = .available
        case .stale:
            remoteStatus = .stale
        case .loading, .unavailable:
            remoteStatus = .unavailable
        }
        pendingQuota = RemoteQuotaSnapshot(
            source: snapshot,
            status: remoteStatus,
            freshness: freshness
        )
        pendingQuotaV2 = RemoteQuotaSnapshotV2(
            source: snapshot,
            status: remoteStatus,
            freshness: freshness,
            grokState: grokState
        )
    }

    private func startConnection() {
        guard websocket == nil,
              let baseURL = URL(string: ServerConfiguration.remoteServerBaseURL(remoteSettings: settings)),
              let token = settings.macAccessToken else { return }
        snapshot.connectionState = .connecting
        let socket = client.connectMacWebSocket(baseURL: baseURL, token: token)
        connectionGeneration &+= 1
        let generation = connectionGeneration
        serverFeatures = []
        lastSentQuota = nil
        lastSentQuotaV2 = nil
        lastSentSkillList = nil
        websocket = socket
        snapshot.connectionState = .connected
        // Successful connect resets the backoff counter — the next failure
        // starts at attempt 1 again.
        retryAttempt = 0
        listenTask = Task {
            await listen(socket, connectionGeneration: generation)
        }
        publishTask = Task { await publishLoop(socket, connectionGeneration: generation) }
        startPingLoop(socket, connectionGeneration: generation)
    }

    private func stopConnection(state: RemoteConnectionState) {
        listenTask?.cancel()
        publishTask?.cancel()
        forcePublishTask?.cancel()
        pingTask?.cancel()
        connectionGeneration &+= 1
        websocket?.close()
        listenTask = nil
        publishTask = nil
        forcePublishTask = nil
        pingTask = nil
        websocket = nil
        serverFeatures = []
        lastSentQuota = nil
        lastSentQuotaV2 = nil
        lastSentSkillList = nil
        snapshot.connectionState = state
        snapshot.aiSessionCount = 0
    }

    /// Send a WS-level ping every 30s. If a ping (or its pong) doesn't
    /// land within 5s, treat the socket as dead and route through the
    /// usual `handleFailure` → reconnect path. Catches dead connections
    /// faster than waiting for `receive()` to error out.
    private func startPingLoop(
        _ socket: any RemoteWebSocket,
        connectionGeneration generation: UInt64
    ) {
        pingTask?.cancel()
        let pingIntervalNanoseconds = self.pingIntervalNanoseconds
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: pingIntervalNanoseconds)
                if Task.isCancelled { return }
                do {
                    try await Self.withTimeout(seconds: 5) {
                        try await socket.sendPing()
                    }
                } catch {
                    await MainActor.run {
                        guard let self else { return }
                        #if DEBUG
                        self.pingFailureCountForTesting &+= 1
                        #endif
                        guard self.publishIsCurrent(generation) else { return }
                        self.handleFailure(error)
                    }
                    return
                }
            }
        }
    }

    private static func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw URLError(.timedOut)
            }
            guard let result = try await group.next() else {
                throw URLError(.timedOut)
            }
            group.cancelAll()
            return result
        }
    }

    private func listen(
        _ socket: any RemoteWebSocket,
        connectionGeneration generation: UInt64
    ) async {
        while !Task.isCancelled {
            do {
                let event = try await socket.receive()
                #if DEBUG
                receivedEventCountForTesting &+= 1
                #endif
                guard publishIsCurrent(generation) else { return }
                handle(event)
            } catch is CancellationError {
                return
            } catch {
                guard publishIsCurrent(generation) else { return }
                handleFailure(error)
                return
            }
        }
    }

    func handle(_ event: RemoteRawWebSocketEvent) {
        switch event.type {
        case "pairing.requested":
            if let payload = try? JSONDecoder.remoteProtocol.decode(RemotePairingRequestedPayload.self, from: event.payload) {
                let date = Self.parseISO8601(payload.requestedAt) ?? Date()
                snapshot.pendingPairingRequests.append(RemotePairingRequest(
                    challengeId: payload.challengeId,
                    phoneDeviceId: payload.phoneDeviceId,
                    displayName: payload.displayName,
                    userAgent: payload.userAgent,
                    requestedAt: date
                ))
            }
        case "presence.update":
            if let payload = try? JSONDecoder.remoteProtocol.decode(RemotePresenceUpdate.self, from: event.payload) {
                snapshot.connectedDeviceNames = payload.phones.map(\.displayName)
            }
        case "phone.input.submit":
            if let payload = try? JSONDecoder.remoteProtocol.decode(RemotePhoneInputSubmit.self, from: event.payload) {
                _ = inputRouter.route(payload, remoteEnabled: settings.enabled)
            }
        case "server.hello":
            if let payload = try? JSONDecoder.remoteProtocol.decode(RemoteServerHello.self, from: event.payload) {
                let negotiated = Set(payload.features)
                guard negotiated != serverFeatures else { break }
                serverFeatures = negotiated
                lastSentQuota = nil
                lastSentQuotaV2 = nil
                lastSentSkillList = nil
                forcePublishTask?.cancel()
                let generation = connectionGeneration
                forcePublishTask = Task { [weak self] in
                    guard !Task.isCancelled, let self, let socket = self.websocket else { return }
                    await self.publishOnce(
                        socket,
                        forceAll: true,
                        connectionGeneration: generation
                    )
                }
            }
        case "phone.refresh.request":
            let payload = try? JSONDecoder.remoteProtocol.decode(
                RemotePhoneRefreshRequest.self,
                from: event.payload
            )
            let scopedSessionId = serverFeatures.contains(RemoteProtocolFeature.sessionScopedRefresh)
                ? payload?.sessionId
                : nil
            forcePublishTask?.cancel()
            forcePublishTask = Task { [weak self] in
                guard !Task.isCancelled else { return }
                await self?.forcePublishNow(
                    sessionId: scopedSessionId,
                    requestId: event.requestId
                )
            }
        case "error":
            if let payload = try? JSONDecoder.remoteProtocol.decode(RemoteErrorEnvelope.self, from: event.payload) {
                let kind = RemoteFailureClassifier.classify(appErrorCode: payload.code, retryAfter: nil)
                if payload.code == "unauthorized" {
                    handleUnauthorized()
                } else if payload.code == "invalid_payload" {
                    cancelReconnect()
                    stopConnection(state: .error("Remote protocol mismatch: \(payload.message)"))
                } else {
                    apply(failureKind: kind)
                }
            }
        default:
            break
        }
    }

    private func publishLoop(
        _ socket: any RemoteWebSocket,
        connectionGeneration: UInt64
    ) async {
        while !Task.isCancelled {
            await publishOnce(
                socket,
                forceAll: false,
                connectionGeneration: connectionGeneration
            )
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    func publishOnce(_ socket: any RemoteWebSocket, forceAll: Bool = false) async {
        await publishOnce(
            socket,
            forceAll: forceAll,
            forceSessionId: nil,
            connectionGeneration: nil
        )
    }

    private func publishOnce(
        _ socket: any RemoteWebSocket,
        forceAll: Bool,
        forceSessionId: String? = nil,
        connectionGeneration: UInt64?
    ) async {
        guard await publishGate.acquire() else { return }
        guard publishIsCurrent(connectionGeneration) else {
            await publishGate.release()
            return
        }
        await publishOnceLocked(
            socket,
            forceAll: forceAll,
            forceSessionId: forceSessionId,
            connectionGeneration: connectionGeneration
        )
        await publishGate.release()
    }

    func waitUntilPublishQueuedForTesting(minimumCount: Int = 1) async {
        await publishGate.waitUntilWaiterQueued(minimumCount: minimumCount)
    }

    private func publishOnceLocked(
        _ socket: any RemoteWebSocket,
        forceAll: Bool,
        forceSessionId: String?,
        connectionGeneration: UInt64?
    ) async {
        defer { try? metrics.flushHarnessSamples() }
        guard publishIsCurrent(connectionGeneration) else { return }
        let sessions = await sessionRegistry.currentSessions()
        guard publishIsCurrent(connectionGeneration) else { return }
        snapshot.aiSessionCount = sessions.filter(\.kind.isAI).count
        let outboundSessions = sessions.map { session in
            guard session.kind == .grok,
                  !serverFeatures.contains(RemoteProtocolFeature.openSessionKinds)
            else { return session }
            return RemoteSessionDescriptor(
                sessionId: session.sessionId,
                title: session.title,
                kind: .other,
                status: session.status,
                lastActiveAt: session.lastActiveAt,
                capabilities: session.capabilities,
                workspaceName: session.workspaceName,
                cwd: session.cwd,
                tabName: session.tabName
            )
        }
        do {
            try await socket.send(RemoteOutboundEvent(
                type: "session.list.replace",
                requestId: "req_sessions_\(Date().timeIntervalSince1970)",
                payload: RemoteSessionListReplace(sessions: outboundSessions)
            ))
        } catch {
            return
        }
        if serverFeatures.contains(RemoteProtocolFeature.quotaPeriodsV2) {
            if let pendingQuotaV2, pendingQuotaV2 != lastSentQuotaV2 {
                do {
                    try await socket.send(RemoteOutboundEvent(
                        type: "quota.snapshot.replace",
                        requestId: "req_quota_\(Date().timeIntervalSince1970)",
                        payload: pendingQuotaV2
                    ))
                    lastSentQuotaV2 = pendingQuotaV2
                } catch {
                    return
                }
            }
        } else if serverFeatures.contains(RemoteProtocolFeature.quotaSnapshot),
                  let pendingQuota,
                  pendingQuota != lastSentQuota {
            do {
                try await socket.send(RemoteOutboundEvent(
                    type: "quota.snapshot.replace",
                    requestId: "req_quota_\(Date().timeIntervalSince1970)",
                    payload: pendingQuota
                ))
                lastSentQuota = pendingQuota
            } catch {
                return
            }
        }
        if serverFeatures.contains(RemoteProtocolFeature.skillList) {
            let skillList = RemoteSkillListReplace(
                skillsBySession: skillScanner.skillsBySession(for: sessions)
            )
            if skillList != lastSentSkillList {
                do {
                    try await socket.send(RemoteOutboundEvent(
                        type: "skill.list.replace",
                        requestId: "req_skills_\(Date().timeIntervalSince1970)",
                        payload: skillList
                    ))
                    lastSentSkillList = skillList
                } catch {
                    return
                }
            }
        }
        guard publishIsCurrent(connectionGeneration) else { return }
        let active = Set(sessions.map(\.sessionId))
        await snapshotter.prune(activeSessionIds: active)
        guard publishIsCurrent(connectionGeneration) else { return }
        for session in sessions {
            guard publishIsCurrent(connectionGeneration) else { return }
            if let forceSessionId, session.sessionId != forceSessionId {
                continue
            }
            guard let registration = sessionRegistry.registeredHandle(forSessionId: session.sessionId) else {
                continue
            }
            let publishMode = serverFeatures.contains(RemoteProtocolFeature.vtSnapshot)
                ? RemoteScreenPublishMode.vtScreenReplace
                : screenPublishMode
            let capture = metrics.beginCapture(sessionId: session.sessionId)
            let screenSnapshot = await snapshotter.makeSnapshot(
                sessionId: session.sessionId,
                handle: registration.handle,
                mode: publishMode,
                force: forceAll || forceSessionId != nil
            )
            guard publishIsCurrent(connectionGeneration) else {
                await snapshotter.discard(
                    sessionId: session.sessionId,
                    mode: publishMode,
                    snapshot: screenSnapshot
                )
                return
            }
            guard sessionRegistry.isCurrent(registration) else {
                await snapshotter.discard(
                    sessionId: session.sessionId,
                    mode: publishMode,
                    snapshot: screenSnapshot
                )
                continue
            }
            guard let screenSnapshot else { continue }
            do {
                switch screenSnapshot {
                case .plainAppend(let output):
                    try await socket.send(RemoteOutboundEvent(
                        type: "session.output.append",
                        requestId: "req_output_\(session.sessionId)_\(output.seq)",
                        payload: output
                    ))
                case .screenReplace(let screen):
                    try await socket.send(RemoteOutboundEvent(
                        type: "session.screen.replace",
                        requestId: "req_screen_\(session.sessionId)_\(screen.seq)",
                        payload: screen
                    ))
                }
            } catch {
                await snapshotter.discard(
                    sessionId: session.sessionId,
                    mode: publishMode,
                    snapshot: screenSnapshot
                )
                return
            }
            metrics.endCaptureToSend(capture)
            guard publishIsCurrent(connectionGeneration) else { return }
        }
    }

    private func forcePublishNow(sessionId: String?, requestId: String?) async {
        guard !Task.isCancelled, let socket = websocket else { return }
        if let sessionId, sessionRegistry.handle(forSessionId: sessionId) == nil {
            await sendRefreshAck(
                socket: socket,
                requestId: requestId,
                status: .sessionMissing,
                sessionId: sessionId
            )
            return
        }
        let generation = connectionGeneration
        await publishOnce(
            socket,
            forceAll: sessionId == nil,
            forceSessionId: sessionId,
            connectionGeneration: generation
        )
        await sendRefreshAck(
            socket: socket,
            requestId: requestId,
            status: .success,
            sessionId: sessionId
        )
    }

    private func sendRefreshAck(
        socket: any RemoteWebSocket,
        requestId: String?,
        status: RemoteRefreshAck.Status,
        sessionId: String?
    ) async {
        guard serverFeatures.contains(RemoteProtocolFeature.refreshAck),
              let requestId else { return }
        try? await socket.send(RemoteOutboundEvent(
            type: "refresh.ack",
            requestId: requestId,
            payload: RemoteRefreshAck(status: status, sessionId: sessionId)
        ))
    }

    private func publishIsCurrent(_ generation: UInt64?) -> Bool {
        guard !Task.isCancelled else { return false }
        guard let generation else { return true }
        return generation == connectionGeneration && websocket != nil
    }

    private func clearEphemeralPairingState() {
        snapshot.pairingChallenge = nil
        snapshot.pendingPairingRequests = []
        snapshot.connectedDeviceNames = []
    }

    private static func parseISO8601(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) {
            return date
        }
        return ISO8601DateFormatter().date(from: value)
    }

    // MARK: - Keep-alive: failure handling

    /// Entry point from `listen()` (and later `publishLoop`/ping). Routes
    /// the error through the classifier and triggers the right action
    /// (retry / honor server delay / stop).
    private func handleFailure(_ error: Error) {
        let kind = classify(error: error)
        apply(failureKind: kind)
    }

    private func classify(error: Error) -> RemoteFailureKind {
        // Network-level — typically NSURLError* domain. NWPathMonitor will
        // also fire for a real outage; treat connection-lost as networkDown
        // so the controller pauses instead of burning retry attempts.
        if let urlErr = error as? URLError {
            switch urlErr.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return .networkDown
            case .userAuthenticationRequired:
                return .revoked
            case .timedOut:
                return .transient
            default:
                return .transient
            }
        }
        return .unknown
    }

    private func apply(failureKind kind: RemoteFailureKind) {
        // No keep-alive: stop dead and surface a plain error.
        guard settings.keepAlive else {
            cancelReconnect()
            stopConnection(state: .error(humanReadable(kind)))
            return
        }
        switch kind {
        case .networkDown:
            cancelReconnect()
            stopConnection(state: .reconnecting(attempt: retryAttempt, nextRetryAt: .distantFuture))
        case .transient, .unknown:
            stopConnection(state: .reconnecting(attempt: retryAttempt + 1, nextRetryAt: Date()))
            retryAttempt += 1
            scheduleReconnect(after: backoffDelay(attempt: retryAttempt))
        case .rateLimited(let after):
            // Server-coordinated delay; reset attempt counter so the
            // post-rate-limit retries don't continue from a high backoff.
            retryAttempt = 0
            stopConnection(state: .rateLimited(until: Date().addingTimeInterval(after)))
            scheduleReconnect(after: after)
        case .revoked:
            cancelReconnect()
            stopConnection(state: .revoked)
        case .deviceRemoved:
            cancelReconnect()
            stopConnection(state: .deviceRemoved)
            // Clear creds so the next "Register again" path is unambiguous.
            var next = settings
            next.macDeviceId = nil
            next.macAccessToken = nil
            onSettingsChange?(next)
        case .versionMismatch:
            cancelReconnect()
            stopConnection(state: .versionMismatch)
        }
    }

    /// `attempt` is 1-indexed (first failure → 1).
    private func backoffDelay(attempt: Int) -> TimeInterval {
        let base: TimeInterval
        switch attempt {
        case 1:  base = 1
        case 2:  base = 2
        case 3:  base = 5
        case 4:  base = 15
        default: base = 30
        }
        let jitter = Double.random(in: -0.33...0.33) * base
        return max(0.5, base + jitter)
    }

    private func scheduleReconnect(after delay: TimeInterval) {
        cancelReconnect()
        let target = Date().addingTimeInterval(delay)
        // For transient retries the `apply(failureKind:)` already set a
        // .reconnecting state; for rateLimited it's already .rateLimited.
        // Update only when we'd otherwise lose info (guard: keep the
        // existing rateLimited window).
        if case .rateLimited = snapshot.connectionState {
            // leave as-is
        } else {
            snapshot.connectionState = .reconnecting(attempt: retryAttempt, nextRetryAt: target)
        }
        let nanos = UInt64(max(0, delay) * 1_000_000_000)
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            await MainActor.run {
                guard let self = self, !Task.isCancelled else { return }
                guard self.settings.enabled, self.settings.keepAlive else { return }
                self.startConnection()
            }
        }
    }

    private func cancelReconnect() {
        reconnectTask?.cancel()
        reconnectTask = nil
    }

    private func humanReadable(_ kind: RemoteFailureKind) -> String {
        switch kind {
        case .revoked:         return "Permission revoked"
        case .deviceRemoved:   return "Device removed"
        case .versionMismatch: return "Version mismatch"
        case .rateLimited:     return "Rate limited"
        case .networkDown:     return "Network unavailable"
        case .transient,
             .unknown:         return "Connection error"
        }
    }

    // MARK: - Observers

    private func wireObservers() {
        guard !observersWired else { return }
        observersWired = true

        pathObserver.$isOnline
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] online in
                self?.networkAvailabilityChanged(online: online)
            }
            .store(in: &cancellables)

        sleepObserver.$isAsleep
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] asleep in
                self?.sleepStateChanged(asleep: asleep)
            }
            .store(in: &cancellables)
    }

    private func networkAvailabilityChanged(online: Bool) {
        guard settings.enabled, settings.keepAlive, settings.isRegistered else { return }
        if online {
            // Skip current backoff: jump straight to a fresh connect.
            retryAttempt = 0
            cancelReconnect()
            // If we're already connected/connecting, leave it alone — the
            // existing socket can keep going.
            switch snapshot.connectionState {
            case .connected, .connecting:
                return
            default:
                startConnection()
            }
        } else {
            cancelReconnect()
            stopConnection(state: .reconnecting(attempt: retryAttempt, nextRetryAt: .distantFuture))
        }
    }

    private func sleepStateChanged(asleep: Bool) {
        guard settings.enabled, settings.keepAlive, settings.isRegistered else { return }
        if asleep {
            cancelReconnect()
            stopConnection(state: .reconnecting(attempt: 0, nextRetryAt: .distantFuture))
        } else {
            retryAttempt = 0
            cancelReconnect()
            startConnection()
        }
    }
}

private actor RemotePublishGate {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    private struct WaiterObserver {
        let minimumCount: Int
        let continuation: CheckedContinuation<Void, Never>
    }

    private var isLocked = false
    private var waiters: [Waiter] = []
    private var waiterObservers: [WaiterObserver] = []

    func acquire() async -> Bool {
        guard !Task.isCancelled else { return false }
        if !isLocked {
            isLocked = true
            return true
        }

        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: false)
                    return
                }
                waiters.append(Waiter(id: id, continuation: continuation))
                let readyObservers = waiterObservers.filter { $0.minimumCount <= waiters.count }
                waiterObservers.removeAll { $0.minimumCount <= waiters.count }
                readyObservers.forEach { $0.continuation.resume() }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(returning: false)
    }

    func waitUntilWaiterQueued(minimumCount: Int) async {
        if waiters.count >= minimumCount { return }
        await withCheckedContinuation { continuation in
            waiterObservers.append(WaiterObserver(
                minimumCount: minimumCount,
                continuation: continuation
            ))
        }
    }

    func release() {
        guard !waiters.isEmpty else {
            isLocked = false
            return
        }
        waiters.removeFirst().continuation.resume(returning: true)
    }
}
