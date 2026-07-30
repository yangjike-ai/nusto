import Combine
import Foundation

@MainActor
protocol HeartbeatScheduling: AnyObject {
    func schedule(after delay: TimeInterval, action: @escaping @MainActor @Sendable () -> Void)
    func cancel()
}

@MainActor
protocol HeartbeatUpdateSink: AnyObject {
    func heartbeatDidFindUpdate(_ update: HeartbeatUpdateInfo)
}

@MainActor
final class HeartbeatController: ObservableObject {
    @Published private(set) var latestServerTime: String?
    @Published private(set) var latestError: String?
    @Published private(set) var latestIntervalSeconds: Int = 3600
    @Published private(set) var isChecking: Bool = false
    @Published private(set) var lastCheckedAt: Date?
    @Published private(set) var latestUpdateAvailable: Bool?

    private let client: HeartbeatClientProtocol
    private let identityStore: InstallationIdentityStore
    private let environmentProvider: () -> HeartbeatEnvironment
    private let scheduler: HeartbeatScheduling
    private let clock: HeartbeatClock
    private weak var updateSink: HeartbeatUpdateSink?
    private var settings: SettingsModel.Remote = .defaults
    /// Beta-channel opt-in, pushed from AppModel's $settings sink. Read at
    /// request-build time, so every outgoing heartbeat reflects the latest
    /// toggle value even though the loop is timer-driven.
    private var acceptBetaUpdates = false
    private var isStarted = false
    private var inFlightTask: Task<Void, Never>?
    /// Invalidates scheduled actions and in-flight requests superseded by a
    /// settings change or a newer heartbeat.
    private var heartbeatGeneration: UInt64 = 0
    private var minimumCheckUntil: Date = .distantPast
    /// A rejected Remote credential must not block public update discovery.
    /// Keep Remote's persisted credential intact for private APIs, but bypass it
    /// for subsequent heartbeats until settings supply a different credential.
    private var rejectedHeartbeatCredentials: HeartbeatCredentials?
    /// Consecutive heartbeat failures, reset on the first success. Drives
    /// the failure backoff so a launch-time failure (e.g. network/proxy
    /// not up yet) retries within a minute instead of going silent for
    /// the full server interval (1h).
    private var consecutiveFailures = 0

    /// Failure backoff: 60s → 120s → 240s → 300s cap. Successes go back
    /// to the server-provided interval.
    static func failureRetryDelay(consecutiveFailures: Int) -> TimeInterval {
        let shift = max(0, consecutiveFailures - 1)
        return min(300, 60 * pow(2, Double(shift)))
    }

    init(
        client: HeartbeatClientProtocol = HeartbeatClient(),
        identityStore: InstallationIdentityStore = InstallationIdentityStore(),
        environmentProvider: @escaping () -> HeartbeatEnvironment = { .live() },
        scheduler: HeartbeatScheduling = TimerHeartbeatScheduler(),
        clock: HeartbeatClock = LiveHeartbeatClock(),
        updateSink: HeartbeatUpdateSink? = nil
    ) {
        self.client = client
        self.identityStore = identityStore
        self.environmentProvider = environmentProvider
        self.scheduler = scheduler
        self.clock = clock
        self.updateSink = updateSink
    }

    deinit {
        inFlightTask?.cancel()
        MainActor.assumeIsolated {
            scheduler.cancel()
        }
    }

    func start(settings: SettingsModel.Remote) {
        self.settings = settings
        rejectedHeartbeatCredentials = nil
        isStarted = true
        schedule(after: 0)
    }

    /// Triggers an immediate heartbeat, bypassing the normal interval.
    /// `minimumVisibleDuration` keeps `isChecking` visible for at least that many seconds
    /// after the response lands — useful for tactile feedback on a button press.
    /// Re-entrant calls while `isChecking` is true are no-ops.
    func triggerNow(minimumVisibleDuration: TimeInterval = 0) {
        guard isStarted else { return }
        guard !isChecking else { return }
        isChecking = true
        minimumCheckUntil = clock.now().addingTimeInterval(max(0, minimumVisibleDuration))
        inFlightTask?.cancel()
        inFlightTask = nil
        schedule(after: 0)
    }

    func apply(settings: SettingsModel.Remote) {
        guard settings != self.settings else {
            return
        }
        self.settings = settings
        rejectedHeartbeatCredentials = nil
        if isStarted {
            inFlightTask?.cancel()
            inFlightTask = nil
            schedule(after: 0)
        }
    }

    /// Pushes the beta-channel opt-in. Unlike `apply(settings:)`, a change
    /// here does NOT force an immediate heartbeat — the toggle only affects
    /// which channel the next request reports, and `triggerNow` (About →
    /// Check for Updates) builds a fresh request with the latest value.
    func apply(acceptBetaUpdates: Bool) {
        self.acceptBetaUpdates = acceptBetaUpdates
    }

    private func schedule(after delay: TimeInterval) {
        heartbeatGeneration &+= 1
        let generation = heartbeatGeneration
        scheduler.schedule(after: delay) { [weak self] in
            guard let self, self.heartbeatGeneration == generation else { return }
            let client = self.client
            let identityStore = self.identityStore
            let environmentProvider = self.environmentProvider
            let settings = self.settings
            let acceptBetaUpdates = self.acceptBetaUpdates
            let retryIntervalSeconds = self.latestIntervalSeconds
            let rejectedHeartbeatCredentials = self.rejectedHeartbeatCredentials
            self.inFlightTask?.cancel()
            self.inFlightTask = Task { [weak self] in
                await Self.performHeartbeat(
                    client: client,
                    identityStore: identityStore,
                    environmentProvider: environmentProvider,
                    settings: settings,
                    acceptBetaUpdates: acceptBetaUpdates,
                    retryIntervalSeconds: retryIntervalSeconds,
                    rejectedCredentials: rejectedHeartbeatCredentials,
                    isCurrent: { [weak self] in
                        self?.heartbeatGeneration == generation
                    },
                    onCredentialsRejected: { [weak self] credentials in
                        guard let self,
                              self.heartbeatGeneration == generation,
                              Self.registeredCredentials(from: self.settings) == credentials else {
                            return
                        }
                        self.rejectedHeartbeatCredentials = credentials
                    },
                    onSuccess: { [weak self] response in
                        guard let self, self.heartbeatGeneration == generation else { return }
                        self.latestServerTime = response.serverTime
                        self.latestError = nil
                        self.latestIntervalSeconds = Self.clampedInterval(response.heartbeatIntervalSeconds)
                        self.lastCheckedAt = self.clock.now()
                        self.consecutiveFailures = 0
                        switch response.update {
                        case .available(let update):
                            self.latestUpdateAvailable = true
                            self.updateSink?.heartbeatDidFindUpdate(update)
                        case .noneAvailable:
                            self.latestUpdateAvailable = false
                        }
                        self.schedule(after: TimeInterval(self.latestIntervalSeconds))
                        self.endChecking()
                    },
                    onFailure: { [weak self] error, intervalSeconds in
                        guard let self, self.heartbeatGeneration == generation else { return }
                        self.latestError = error.localizedDescription
                        self.consecutiveFailures += 1
                        // Short backoff on failure — NOT the (possibly 1h)
                        // server interval, or a failed launch-time check
                        // (e.g. network/proxy not up yet) would hide an
                        // available update for a full hour.
                        _ = intervalSeconds
                        self.schedule(after: Self.failureRetryDelay(consecutiveFailures: self.consecutiveFailures))
                        self.endChecking()
                    }
                )
            }
        }
    }

    private static func performHeartbeat(
        client: HeartbeatClientProtocol,
        identityStore: InstallationIdentityStore,
        environmentProvider: () -> HeartbeatEnvironment,
        settings: SettingsModel.Remote,
        acceptBetaUpdates: Bool,
        retryIntervalSeconds: Int,
        rejectedCredentials: HeartbeatCredentials?,
        isCurrent: @escaping @MainActor () -> Bool,
        onCredentialsRejected: @escaping @MainActor (HeartbeatCredentials) -> Void,
        onSuccess: @escaping @MainActor (HeartbeatResponse) -> Void,
        onFailure: @escaping @MainActor (Error, Int) -> Void
    ) async {
        do {
            let registeredCredentials = registeredCredentials(from: settings)
            let heartbeatCredentials = registeredCredentials == rejectedCredentials
                ? nil
                : registeredCredentials
            let request = try makeRequest(
                identityStore: identityStore,
                environmentProvider: environmentProvider,
                credentials: heartbeatCredentials,
                acceptBetaUpdates: acceptBetaUpdates
            )
            guard let baseURL = URL(string: ServerConfiguration.remoteServerBaseURL(remoteSettings: settings)) else {
                throw RemoteClientError.invalidBaseURL
            }

            let response: HeartbeatResponse
            do {
                response = try await client.sendHeartbeat(
                    baseURL: baseURL,
                    token: heartbeatCredentials?.token,
                    request: request
                )
            } catch {
                guard let heartbeatCredentials,
                      isUnauthorizedHeartbeatError(error) else {
                    throw error
                }
                guard !Task.isCancelled, isCurrent() else { return }

                onCredentialsRejected(heartbeatCredentials)
                let anonymousRequest = try makeRequest(
                    identityStore: identityStore,
                    environmentProvider: environmentProvider,
                    credentials: nil,
                    acceptBetaUpdates: acceptBetaUpdates
                )
                response = try await client.sendHeartbeat(
                    baseURL: baseURL,
                    token: nil,
                    request: anonymousRequest
                )
            }

            guard !Task.isCancelled, isCurrent() else { return }
            onSuccess(response)
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            onFailure(error, retryIntervalSeconds)
        }
    }

    private static func makeRequest(
        identityStore: InstallationIdentityStore,
        environmentProvider: () -> HeartbeatEnvironment,
        credentials: HeartbeatCredentials?,
        acceptBetaUpdates: Bool
    ) throws -> HeartbeatRequest {
        let environment = environmentProvider()
        return HeartbeatRequest(
            protocolVersion: 1,
            installationId: try identityStore.getOrCreateInstallationID(),
            macDeviceId: credentials?.macDeviceId,
            appVersion: environment.appVersion,
            buildNumber: environment.buildNumber,
            platform: environment.platform,
            arch: environment.arch,
            // The user toggle can only upgrade the base channel (Info.plist
            // NustoReleaseChannel, default "stable") to "beta" — a build-
            // pinned channel stays authoritative when the toggle is off.
            channel: acceptBetaUpdates ? "beta" : environment.channel,
            osVersion: environment.osVersion,
            locale: environment.locale,
            timezone: environment.timezone,
            features: HeartbeatFeatures(remotePairing: true, releaseCheck: true),
            metadata: [:]
        )
    }

    private static func registeredCredentials(from settings: SettingsModel.Remote) -> HeartbeatCredentials? {
        guard let macDeviceId = nonEmpty(settings.macDeviceId),
              let token = nonEmpty(settings.macAccessToken) else {
            return nil
        }
        return HeartbeatCredentials(macDeviceId: macDeviceId, token: token)
    }

    private static func isUnauthorizedHeartbeatError(_ error: Error) -> Bool {
        guard let remoteError = error as? RemoteClientError else {
            return false
        }
        switch remoteError {
        case .remoteError(let code, _):
            return code.caseInsensitiveCompare("MAC_UNAUTHORIZED") == .orderedSame
        case .httpStatus(let status, _):
            return status == 401
        default:
            return false
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func endChecking() {
        let remaining = max(0, minimumCheckUntil.timeIntervalSince(clock.now()))
        if remaining <= 0 {
            isChecking = false
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.clock.sleep(seconds: remaining)
            self.isChecking = false
        }
    }

    private static func clampedInterval(_ value: Int) -> Int {
        min(max(value, 60), 86_400)
    }
}

private struct HeartbeatCredentials: Equatable, Sendable {
    let macDeviceId: String
    let token: String
}

@MainActor
final class TimerHeartbeatScheduler: HeartbeatScheduling {
    private var timer: Timer?

    deinit {
        MainActor.assumeIsolated {
            timer?.invalidate()
        }
    }

    func schedule(after delay: TimeInterval, action: @escaping @MainActor @Sendable () -> Void) {
        cancel()
        let timer = Timer(timeInterval: delay, repeats: false) { _ in
            Task { @MainActor in
                action()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
    }
}
