import XCTest
@testable import Nusto

final class RemoteControllerTests: XCTestCase {
    @MainActor
    func testApplySettingsSetsUnregisteredAndDisabledStates() {
        let controller = RemoteController(client: FakeRemoteClient())

        controller.apply(settings: .defaults)
        XCTAssertEqual(controller.snapshot.connectionState, .unregistered)

        var registered = SettingsModel.Remote.defaults
        registered.macDeviceId = "mac_1"
        registered.macAccessToken = "token"
        registered.enabled = false
        controller.apply(settings: registered)

        XCTAssertEqual(controller.snapshot.connectionState, .disabled)
    }

    @MainActor
    func testRegisterStoresReturnedCredentialAndEnablesRemote() async throws {
        let fake = FakeRemoteClient()
        let controller = RemoteController(client: fake)
        var saved: SettingsModel.Remote?
        controller.onSettingsChange = { saved = $0 }

        try await controller.register(
            settings: .defaults,
            inviteToken: "invite",
            deviceLabel: "Quying MacBook Pro"
        )

        XCTAssertEqual(saved?.macDeviceId, "mac_fake")
        XCTAssertEqual(saved?.macAccessToken, "token_fake")
        XCTAssertEqual(saved?.deviceLabel, "Quying MacBook Pro")
        XCTAssertEqual(saved?.enabled, true)

        controller.setEnabled(false)
    }

    @MainActor
    func testCreatePairingChallengeStoresParsedChallenge() async {
        let controller = RemoteController(client: FakeRemoteClient())
        var registered = SettingsModel.Remote.defaults
        registered.enabled = true
        registered.macDeviceId = "mac_1"
        registered.macAccessToken = "token"
        controller.apply(settings: registered)

        await controller.createPairingChallenge()

        XCTAssertEqual(controller.snapshot.pairingChallenge?.challengeId, "pair_fake")
        XCTAssertEqual(controller.snapshot.pairingChallenge?.pairingCode, "nusto_pair_fake")

        controller.setEnabled(false)
    }
}

private final class FakeRemoteClient: RemoteClientProtocol, @unchecked Sendable {
    func register(baseURL: URL, inviteToken: String, deviceLabel: String) async throws -> RemoteRegisterResponse {
        RemoteRegisterResponse(macDeviceId: "mac_fake", macAccessToken: "token_fake", serverTime: "now")
    }

    func createPairingChallenge(baseURL: URL, token: String) async throws -> RemoteCreatePairingChallengeResponse {
        RemoteCreatePairingChallengeResponse(
            challengeId: "pair_fake",
            pairingUrl: "http://localhost:3000/pair/pair_fake?code=nusto_pair_fake",
            expiresAt: "2026-05-04T00:05:00.000Z"
        )
    }

    func approvePairing(
        baseURL: URL,
        token: String,
        challengeId: String,
        phoneDeviceId: String,
        label: String
    ) async throws -> RemoteApprovePairingResponse {
        RemoteApprovePairingResponse(bindingId: "bind_fake", status: "approved")
    }

    func rejectPairing(baseURL: URL, token: String, challengeId: String) async throws {}

    func connectMacWebSocket(baseURL: URL, token: String) -> any RemoteWebSocket {
        FakeWebSocket()
    }
}

private final class FakeWebSocket: RemoteWebSocket, @unchecked Sendable {
    func receive() async throws -> RemoteRawWebSocketEvent {
        try await Task.sleep(nanoseconds: 10_000_000)
        throw CancellationError()
    }

    func send<P: Codable & Equatable>(_ event: RemoteOutboundEvent<P>) async throws {}

    func close() {}
}
