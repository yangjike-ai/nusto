import XCTest
@testable import Nusto

final class RemoteControllerTests: XCTestCase {
    @MainActor
    func testPublishOnceCapturesAllStagesAndCaptureToSendWithoutChangingWireEvents() async throws {
        let outputDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let outputURL = outputDirectory.appendingPathComponent("nusto-remote-stages.json")
        defer { try? FileManager.default.removeItem(at: outputDirectory) }
        let metrics = RemotePublishMetrics(outputURL: outputURL)
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000076")!
        let registry = RemoteSessionRegistry(
            processSnapshot: {
                [
                    ProcInfo(pid: 10, ppid: 1, name: "zsh"),
                    ProcInfo(pid: 11, ppid: 10, name: "claude")
                ]
            },
            metrics: metrics
        )
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Profile",
            foregroundPID: 10,
            visibleText: "profile output"
        ))
        let controller = RemoteController(
            client: FakeRemoteClient(),
            sessionRegistry: registry,
            snapshotter: RemoteScreenSnapshotter(metrics: metrics),
            metrics: metrics
        )
        let socket = MetricsFakeWebSocket(metrics: metrics)

        await controller.publishOnce(socket)

        let capture = try JSONDecoder().decode(
            RemotePublishMetricsCapture.self,
            from: Data(contentsOf: outputURL)
        )
        XCTAssertEqual(Set(capture.stageSamples.map(\.stage)), Set(RemotePublishStage.allCases))
        XCTAssertEqual(capture.captureToSendSamples.map(\.sessionId), [
            RemoteSessionRegistry.sessionId(for: paneId)
        ])
        XCTAssertEqual(socket.sentTypes, ["session.list.replace", "session.screen.replace"])
    }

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
            deviceLabel: "Quying MacBook Pro"
        )

        XCTAssertEqual(saved?.macDeviceId, "mac_fake")
        XCTAssertEqual(saved?.macAccessToken, "token_fake")
        XCTAssertEqual(saved?.deviceLabel, "Quying MacBook Pro")
        XCTAssertEqual(saved?.enabled, true)
        XCTAssertEqual(saved?.show, true,
                       "register() must auto-surface the titlebar icon on first pair")

        controller.setEnabled(false)
    }

    @MainActor
    func testRegisterUsesConfiguredServerURL() async throws {
        let fake = FakeRemoteClient()
        let controller = RemoteController(client: fake)

        try await controller.register(
            settings: .defaults,
            deviceLabel: "Quying MacBook Pro"
        )

        XCTAssertEqual(fake.lastBaseURL?.absoluteString, "https://nusto-remote.alibaba-inc.com")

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

    @MainActor
    func testPublishOnceUsesPlainScreenReplaceModeByDefault() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000077")!
        let registry = Self.aiRegistry(paneId: paneId, visibleText: "plain screen")
        let controller = RemoteController(client: FakeRemoteClient(), sessionRegistry: registry)
        let socket = FakeWebSocket()

        await controller.publishOnce(socket)

        XCTAssertEqual(socket.sentTypes, ["session.list.replace", "session.screen.replace"])
        XCTAssertEqual(socket.sentPayloads.last?["session_id"] as? String, RemoteSessionRegistry.sessionId(for: paneId))
        XCTAssertEqual(socket.sentPayloads.last?["seq"] as? Int, 1)
        XCTAssertEqual(socket.sentPayloads.last?["format"] as? String, "plain")
        XCTAssertEqual(socket.sentPayloads.last?["data"] as? String, "plain screen")
    }

    @MainActor
    func testServerHelloVTSnapshotCapabilitySwitchesPublishFormat() async throws {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000075")!
        let registry = RemoteSessionRegistry(processSnapshot: {
            [
                ProcInfo(pid: 10, ppid: 1, name: "zsh"),
                ProcInfo(pid: 11, ppid: 10, name: "claude")
            ]
        })
        let vt = "\u{1B}[2Jhello\u{1B}[5;7H"
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 10,
            visibleText: "hello",
            vtScreenText: vt
        ))
        let controller = RemoteController(
            client: FakeRemoteClient(),
            sessionRegistry: registry
        )
        let socket = FakeWebSocket()

        await controller.publishOnce(socket)
        XCTAssertEqual(socket.sentPayloads.last?["format"] as? String, "plain")

        let hello = try JSONEncoder.remoteProtocol.encode(RemoteServerHello(
            protocolVersion: 1,
            features: ["vt_snapshot"]
        ))
        controller.handle(RemoteRawWebSocketEvent(
            type: "server.hello",
            requestId: nil,
            payload: hello
        ))
        await controller.publishOnce(socket)

        XCTAssertEqual(socket.sentPayloads.last?["format"] as? String, "vt")
        XCTAssertEqual(socket.sentPayloads.last?["data"] as? String, vt)
    }

    @MainActor
    func testPublishOnceCanSendPlainAppendWhenModeIsEnabled() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000077")!
        let registry = Self.aiRegistry(paneId: paneId, visibleText: "plain screen")
        let controller = RemoteController(
            client: FakeRemoteClient(),
            sessionRegistry: registry,
            screenPublishMode: .plainAppend
        )
        let socket = FakeWebSocket()

        await controller.publishOnce(socket)

        XCTAssertEqual(socket.sentTypes, ["session.list.replace", "session.output.append"])
        XCTAssertEqual(socket.sentPayloads.last?["text"] as? String, "plain screen")
    }

    @MainActor
    func testPublishOnceDoesNotMixCapturedSessionWithReplacementHandle() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000078")!
        let snapshotter = SuspendedRemoteProcessSnapshotter()
        let registry = RemoteSessionRegistry(processSnapshotter: snapshotter)
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Old terminal",
            foregroundPID: 10,
            visibleText: "old output"
        ))
        let controller = RemoteController(client: FakeRemoteClient(), sessionRegistry: registry)
        let socket = FakeWebSocket()

        let publishTask = Task { @MainActor in
            await controller.publishOnce(socket)
        }
        await snapshotter.waitUntilStarted()
        registry.removeTerminal(paneId: paneId)
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Replacement terminal",
            foregroundPID: 20,
            visibleText: "replacement output"
        ))
        await snapshotter.resume()
        await publishTask.value

        XCTAssertEqual(socket.sentTypes, ["session.list.replace"])
        XCTAssertEqual((socket.sentPayloads.first?["sessions"] as? [[String: Any]])?.count, 0)
    }

    @MainActor
    func testPublishOnceDropsSnapshotWhenPaneIsReplacedDuringProcessing() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000079")!
        let registry = Self.aiRegistry(paneId: paneId, visibleText: "old output")
        let normalizer = BlockingFirstNormalizer()
        let snapshotter = RemoteScreenSnapshotter(
            processor: RemoteSnapshotProcessor(normalize: { normalizer.normalize($0) })
        )
        let controller = RemoteController(
            client: FakeRemoteClient(),
            sessionRegistry: registry,
            snapshotter: snapshotter
        )
        let socket = FakeWebSocket()

        let publishTask = Task { @MainActor in
            await controller.publishOnce(socket)
        }
        await normalizer.waitUntilStarted()
        registry.removeTerminal(paneId: paneId)
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Replacement terminal",
            foregroundPID: 10,
            visibleText: "replacement output"
        ))
        normalizer.resume()
        await publishTask.value

        XCTAssertEqual(socket.sentTypes, ["session.list.replace"])

        await controller.publishOnce(socket)

        XCTAssertEqual(socket.sentTypes, [
            "session.list.replace",
            "session.list.replace",
            "session.screen.replace"
        ])
        XCTAssertEqual(socket.sentPayloads.last?["data"] as? String, "replacement output")
        XCTAssertEqual(socket.sentPayloads.last?["seq"] as? Int, 1)
    }

    @MainActor
    func testConcurrentForceWaitsForInFlightABAPublishAndStartsAtSequenceOne() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000080")!
        let registry = Self.aiRegistry(paneId: paneId, visibleText: "old output")
        let normalizer = BlockingFirstNormalizer()
        let snapshotter = RemoteScreenSnapshotter(
            processor: RemoteSnapshotProcessor(normalize: { normalizer.normalize($0) })
        )
        let controller = RemoteController(
            client: FakeRemoteClient(),
            sessionRegistry: registry,
            snapshotter: snapshotter
        )
        let socket = FakeWebSocket()

        let stalePublish = Task { @MainActor in
            await controller.publishOnce(socket)
        }
        await normalizer.waitUntilStarted()
        registry.removeTerminal(paneId: paneId)
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Replacement terminal",
            foregroundPID: 10,
            visibleText: "replacement output"
        ))

        let forcedPublish = Task { @MainActor in
            await controller.publishOnce(socket, forceAll: true)
        }
        await controller.waitUntilPublishQueuedForTesting()

        XCTAssertEqual(
            socket.sentTypes,
            ["session.list.replace"],
            "a concurrent force publish must wait instead of interleaving its list"
        )

        normalizer.resume()
        await stalePublish.value
        await forcedPublish.value

        XCTAssertEqual(socket.sentTypes, [
            "session.list.replace",
            "session.list.replace",
            "session.screen.replace"
        ])
        XCTAssertEqual(socket.sentPayloads.last?["data"] as? String, "replacement output")
        XCTAssertEqual(socket.sentPayloads.last?["seq"] as? Int, 1)
    }

    @MainActor
    func testDisconnectCancelsQueuedForceAndDiscardsOldConnectionSnapshot() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000081")!
        let registry = Self.aiRegistry(paneId: paneId, visibleText: "current output")
        let normalizer = BlockingFirstNormalizer()
        let snapshotter = RemoteScreenSnapshotter(
            processor: RemoteSnapshotProcessor(normalize: { normalizer.normalize($0) })
        )
        let oldSocket = FakeWebSocket()
        let newSocket = FakeWebSocket()
        let controller = RemoteController(
            client: SequencedFakeRemoteClient(sockets: [oldSocket, newSocket]),
            sessionRegistry: registry,
            snapshotter: snapshotter
        )
        var registered = SettingsModel.Remote.defaults
        registered.macDeviceId = "mac_1"
        registered.macAccessToken = "token"
        registered.enabled = true

        controller.apply(settings: registered)
        await normalizer.waitUntilStarted()
        controller.handle(RemoteRawWebSocketEvent(
            type: "phone.refresh.request",
            requestId: nil,
            payload: Data()
        ))
        await controller.waitUntilPublishQueuedForTesting()

        registered.enabled = false
        controller.apply(settings: registered)
        registered.enabled = true
        controller.apply(settings: registered)
        normalizer.resume()

        await waitUntil { newSocket.sentTypes.contains("session.screen.replace") }

        XCTAssertEqual(oldSocket.sentTypes, ["session.list.replace"])
        XCTAssertEqual(newSocket.sentTypes, ["session.list.replace", "session.screen.replace"])
        XCTAssertEqual(newSocket.sentPayloads.last?["seq"] as? Int, 1)
    }

    @MainActor
    func testSuccessfulOutputSendRemainsCommittedWhenConnectionStopsBeforeReturn() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000083")!
        let registry = Self.aiRegistry(paneId: paneId, visibleText: "committed output")
        let oldSocket = SuccessfulBlockingOutputWebSocket()
        let newSocket = FakeWebSocket()
        let controller = RemoteController(
            client: SequencedFakeRemoteClient(sockets: [oldSocket, newSocket]),
            sessionRegistry: registry
        )
        var registered = SettingsModel.Remote.defaults
        registered.macDeviceId = "mac_1"
        registered.macAccessToken = "token"
        registered.enabled = true

        controller.apply(settings: registered)
        await oldSocket.waitUntilOutputSendStarted()
        XCTAssertEqual(oldSocket.screenSequences, [1])

        registered.enabled = false
        controller.apply(settings: registered)
        registered.enabled = true
        controller.apply(settings: registered)
        await controller.waitUntilPublishQueuedForTesting()
        controller.handle(RemoteRawWebSocketEvent(
            type: "phone.refresh.request",
            requestId: nil,
            payload: Data()
        ))
        await controller.waitUntilPublishQueuedForTesting(minimumCount: 2)
        await oldSocket.resumeOutputSend()

        await waitUntil { newSocket.sentPayloads.compactMap { $0["seq"] as? Int }.contains(2) }

        XCTAssertEqual(oldSocket.screenSequences, [1])
        XCTAssertEqual(newSocket.sentPayloads.compactMap { $0["seq"] as? Int }, [2])

        registered.enabled = false
        controller.apply(settings: registered)
    }

    @MainActor
    func testNilSnapshotFromReplacedPaneDoesNotPoisonReplacementRawFastPath() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000082")!
        let registry = Self.aiRegistry(paneId: paneId, visibleText: "published raw")
        let normalizer = BlockingSecondNormalizer(normalized: "stable")
        let snapshotter = RemoteScreenSnapshotter(
            processor: RemoteSnapshotProcessor(normalize: { normalizer.normalize($0) })
        )
        let controller = RemoteController(
            client: FakeRemoteClient(),
            sessionRegistry: registry,
            snapshotter: snapshotter
        )
        let socket = FakeWebSocket()

        await controller.publishOnce(socket)
        registry.removeTerminal(paneId: paneId)
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Stale terminal",
            foregroundPID: 10,
            visibleText: "replacement raw"
        ))

        let stalePublish = Task { @MainActor in
            await controller.publishOnce(socket)
        }
        await normalizer.waitUntilStarted()
        registry.removeTerminal(paneId: paneId)
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Replacement terminal",
            foregroundPID: 10,
            visibleText: "replacement raw"
        ))
        normalizer.resume()
        await stalePublish.value

        await controller.publishOnce(socket)

        XCTAssertEqual(socket.sentTypes, [
            "session.list.replace",
            "session.screen.replace",
            "session.list.replace",
            "session.list.replace",
            "session.screen.replace"
        ])
        XCTAssertEqual(socket.sentPayloads.last?["data"] as? String, "stable")
        XCTAssertEqual(socket.sentPayloads.last?["seq"] as? Int, 2)
    }

    @MainActor
    func testHandlePresenceUpdateReplacesConnectedDeviceNames() throws {
        let controller = RemoteController(client: FakeRemoteClient())
        let payload = try JSONEncoder.remoteProtocol.encode(RemotePresenceUpdate(phones: [
            RemoteConnectedPhone(bindingId: "bind_1", displayName: "Alice's iPhone"),
            RemoteConnectedPhone(bindingId: "bind_2", displayName: "Bob's Pixel")
        ]))
        let event = RemoteRawWebSocketEvent(
            type: "presence.update",
            requestId: nil,
            payload: payload
        )

        controller.handle(event)

        XCTAssertEqual(controller.snapshot.connectedDeviceNames, ["Alice's iPhone", "Bob's Pixel"])
    }

    @MainActor
    func testHandlePresenceUpdateClearsListWhenPhonesEmpty() throws {
        let controller = RemoteController(client: FakeRemoteClient())
        // Seed an existing name via a prior presence.update event.
        let seedPayload = try JSONEncoder.remoteProtocol.encode(RemotePresenceUpdate(phones: [
            RemoteConnectedPhone(bindingId: "bind_stale", displayName: "Stale Phone")
        ]))
        controller.handle(RemoteRawWebSocketEvent(type: "presence.update", requestId: nil, payload: seedPayload))

        let payload = try JSONEncoder.remoteProtocol.encode(RemotePresenceUpdate(phones: []))
        let event = RemoteRawWebSocketEvent(
            type: "presence.update",
            requestId: nil,
            payload: payload
        )

        controller.handle(event)

        XCTAssertEqual(controller.snapshot.connectedDeviceNames, [])
    }

    @MainActor
    func testPublishOnceSkipsEmptyScreenSnapshot() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000077")!
        let registry = Self.aiRegistry(paneId: paneId, visibleText: "")
        let controller = RemoteController(
            client: FakeRemoteClient(),
            sessionRegistry: registry,
            screenPublishMode: .plainScreenReplace
        )
        let socket = FakeWebSocket()

        await controller.publishOnce(socket)

        XCTAssertEqual(socket.sentTypes, ["session.list.replace"])
    }

    @MainActor
    func testHandleUnauthorized_clearsCreds_andGoesUnregistered() {
        let controller = RemoteController(client: FakeRemoteClient())
        var registered = SettingsModel.Remote.defaults
        registered.macDeviceId = "mac_1"
        registered.macAccessToken = "token_1"
        registered.enabled = true
        controller.apply(settings: registered)

        var saved: SettingsModel.Remote?
        controller.onSettingsChange = { saved = $0 }

        controller.handleUnauthorized()

        XCTAssertNil(saved?.macDeviceId)
        XCTAssertNil(saved?.macAccessToken)
        XCTAssertEqual(controller.snapshot.connectionState, .unregistered)
    }

    @MainActor
    func testHandleErrorEvent_unauthorized_clearsCreds() throws {
        let controller = RemoteController(client: FakeRemoteClient())
        var registered = SettingsModel.Remote.defaults
        registered.macDeviceId = "mac_1"
        registered.macAccessToken = "token_1"
        registered.enabled = true
        controller.apply(settings: registered)

        var saved: SettingsModel.Remote?
        controller.onSettingsChange = { saved = $0 }

        let errorPayload = try JSONEncoder.remoteProtocol.encode(
            RemoteErrorEnvelope(code: "unauthorized", message: "Mac access token is invalid", requestId: nil)
        )
        let event = RemoteRawWebSocketEvent(type: "error", requestId: nil, payload: errorPayload)

        controller.handle(event)

        XCTAssertNil(saved?.macDeviceId)
        XCTAssertNil(saved?.macAccessToken)
        XCTAssertEqual(controller.snapshot.connectionState, .unregistered)
    }

    @MainActor
    func testHandleErrorEvent_invalidPayloadStopsRetryAndSurfacesProtocolMismatch() throws {
        let controller = RemoteController(client: FakeRemoteClient())
        var registered = SettingsModel.Remote.defaults
        registered.macDeviceId = "mac_1"
        registered.macAccessToken = "token_1"
        registered.enabled = true
        controller.apply(settings: registered)

        let errorPayload = try JSONEncoder.remoteProtocol.encode(
            RemoteErrorEnvelope(
                code: "invalid_payload",
                message: "Realtime event payload is invalid",
                requestId: "req_sessions_1"
            )
        )

        controller.handle(RemoteRawWebSocketEvent(
            type: "error",
            requestId: "req_sessions_1",
            payload: errorPayload
        ))

        XCTAssertEqual(
            controller.snapshot.connectionState,
            .error("Remote protocol mismatch: Realtime event payload is invalid")
        )
    }

    @MainActor
    func testForget_clearsCredsAndDisables() {
        let controller = RemoteController(client: FakeRemoteClient())
        var registered = SettingsModel.Remote.defaults
        registered.macDeviceId = "mac_1"
        registered.macAccessToken = "token_1"
        registered.enabled = true
        controller.apply(settings: registered)

        var saved: SettingsModel.Remote?
        controller.onSettingsChange = { saved = $0 }

        controller.forget()

        XCTAssertNil(saved?.macDeviceId)
        XCTAssertNil(saved?.macAccessToken)
        XCTAssertEqual(saved?.enabled, false)
        XCTAssertEqual(controller.snapshot.connectionState, .unregistered)
    }

    @MainActor
    func testDisablingRemoteClearsEphemeralPairingState() async throws {
        let controller = RemoteController(client: FakeRemoteClient())
        var registered = SettingsModel.Remote.defaults
        registered.macDeviceId = "mac_1"
        registered.macAccessToken = "token_1"
        registered.enabled = true
        controller.apply(settings: registered)

        await controller.createPairingChallenge()
        let requestPayload = try JSONEncoder.remoteProtocol.encode(
            RemotePairingRequestedPayload(
                challengeId: "pair_1",
                phoneDeviceId: "phone_1",
                displayName: "Qu's iPhone",
                userAgent: "Mobile Safari",
                requestedAt: "2026-07-23T04:00:00Z"
            )
        )
        controller.handle(RemoteRawWebSocketEvent(
            type: "pairing.requested",
            requestId: nil,
            payload: requestPayload
        ))
        let presencePayload = try JSONEncoder.remoteProtocol.encode(
            RemotePresenceUpdate(phones: [
                RemoteConnectedPhone(bindingId: "bind_1", displayName: "Qu's iPhone")
            ])
        )
        controller.handle(RemoteRawWebSocketEvent(
            type: "presence.update",
            requestId: nil,
            payload: presencePayload
        ))

        registered.enabled = false
        controller.apply(settings: registered)

        XCTAssertNil(controller.snapshot.pairingChallenge)
        XCTAssertTrue(controller.snapshot.pendingPairingRequests.isEmpty)
        XCTAssertTrue(controller.snapshot.connectedDeviceNames.isEmpty)
    }

    func testRemoteCodableTolerantOfMissingShowAndServerBaseURLKeys() throws {
        // Simulate a settings.json from before `show` and `useDebugServer` existed,
        // and still containing the legacy `serverBaseURL` field — must decode cleanly.
        let legacyJSON = """
        {
          "enabled": true,
          "serverBaseURL": "https://relay.example.com",
          "deviceLabel": "Old Mac",
          "macDeviceId": "mac_legacy",
          "macAccessToken": "token_legacy"
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(SettingsModel.Remote.self, from: legacyJSON)

        XCTAssertEqual(decoded.enabled, true)
        XCTAssertEqual(decoded.show, false, "Legacy JSON must default `show` to false")
        XCTAssertEqual(decoded.useDebugServer, false, "Legacy JSON must default `useDebugServer` to false")
        XCTAssertEqual(decoded.deviceLabel, "Old Mac")
        XCTAssertEqual(decoded.macDeviceId, "mac_legacy")
        XCTAssertEqual(decoded.macAccessToken, "token_legacy")
        // serverBaseURL is silently ignored — not decoded, not stored
    }

    @MainActor
    func testPublishOnceForceAllRepublishesScreenWhenContentUnchanged() async {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000099")!
        let registry = Self.aiRegistry(paneId: paneId, visibleText: "same screen")
        let controller = RemoteController(client: FakeRemoteClient(), sessionRegistry: registry)
        let socket = FakeWebSocket()

        await controller.publishOnce(socket)
        await controller.publishOnce(socket)
        await controller.publishOnce(socket, forceAll: true)

        XCTAssertEqual(socket.sentTypes, [
            "session.list.replace",
            "session.screen.replace",
            "session.list.replace",
            "session.list.replace",
            "session.screen.replace"
        ])
        XCTAssertEqual(
            socket.sentPayloads.compactMap { $0["seq"] as? Int },
            [1, 2],
            "force refresh must emit the next screen sequence"
        )
    }

    @MainActor
    func testHandleRefreshRequestForcePublishesViaCurrentSocket() async throws {
        let targetPaneId = UUID(uuidString: "00000000-0000-0000-0000-0000000000BB")!
        let otherPaneId = UUID(uuidString: "00000000-0000-0000-0000-0000000000BC")!
        let registry = Self.aiRegistry(paneId: targetPaneId, visibleText: "needs refresh")
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: otherPaneId,
            title: "Other",
            foregroundPID: 10,
            visibleText: "other screen"
        ))
        let socket = FakeWebSocket()
        let controller = RemoteController(
            client: FakeRemoteClientWithSocket(socket: socket),
            sessionRegistry: registry
        )
        var registered = SettingsModel.Remote.defaults
        registered.macDeviceId = "mac_1"
        registered.macAccessToken = "token"
        registered.enabled = true
        controller.apply(settings: registered)

        // Wait for the publish loop to emit the initial pair.
        await waitUntil {
            socket.sentTypes.filter { $0 == "session.screen.replace" }.count == 2
        }
        let hello = try JSONEncoder.remoteProtocol.encode(RemoteServerHello(
            protocolVersion: 1,
            features: ["session_scoped_refresh", "refresh_ack"]
        ))
        controller.handle(RemoteRawWebSocketEvent(
            type: "server.hello",
            requestId: nil,
            payload: hello
        ))
        let baselineCount = socket.sentTypes.count

        let payload = try JSONEncoder.remoteProtocol.encode(
            RemotePhoneRefreshRequest(
                bindingId: "bind_1",
                sessionId: RemoteSessionRegistry.sessionId(for: targetPaneId),
                requestedBy: "Phone"
            )
        )
        controller.handle(RemoteRawWebSocketEvent(
            type: "phone.refresh.request",
            requestId: "refresh_1",
            payload: payload
        ))

        // Allow the dispatched force publish to run.
        await waitUntil { socket.sentTypes.contains("refresh.ack") }

        let addedTypes = Array(socket.sentTypes.suffix(from: baselineCount))
        let addedPayloads = Array(socket.sentPayloads.suffix(from: baselineCount))
        let refreshedSessionIds = zip(addedTypes, addedPayloads).compactMap { type, payload in
            type == "session.screen.replace" ? payload["session_id"] as? String : nil
        }
        XCTAssertEqual(
            refreshedSessionIds,
            [RemoteSessionRegistry.sessionId(for: targetPaneId)],
            "scoped refresh must not re-emit other sessions"
        )
        XCTAssertEqual(addedTypes.last, "refresh.ack")
        XCTAssertEqual(addedPayloads.last?["status"] as? String, "success")

        controller.setEnabled(false)
    }

    @MainActor
    func testQuotaSnapshotPublishesOnlyAfterServerAdvertisesCapability() async throws {
        let controller = RemoteController(client: FakeRemoteClient())
        let socket = FakeWebSocket()
        controller.updateQuota(
            snapshot: .empty,
            status: .available,
            freshness: .fresh
        )

        await controller.publishOnce(socket)
        XCTAssertFalse(socket.sentTypes.contains("quota.snapshot.replace"))

        let hello = try JSONEncoder.remoteProtocol.encode(RemoteServerHello(
            protocolVersion: 1,
            features: ["quota_snapshot"]
        ))
        controller.handle(RemoteRawWebSocketEvent(
            type: "server.hello",
            requestId: nil,
            payload: hello
        ))
        await controller.publishOnce(socket)
        await controller.publishOnce(socket)

        XCTAssertEqual(
            socket.sentTypes.filter { $0 == "quota.snapshot.replace" }.count,
            1,
            "unchanged quota should not be re-sent every publish tick"
        )
    }

    @MainActor
    func testQuotaProtocolNegotiationSwitchesV1AndV2WithoutCrossProtocolDedup() async throws {
        let controller = RemoteController(client: FakeRemoteClient())
        let socket = FakeWebSocket()
        controller.updateQuota(
            snapshot: Self.quotaSnapshotFixture(),
            status: .available,
            freshness: .fresh,
            grokState: .available(Self.grokSnapshotFixture())
        )

        let legacyHello = try JSONEncoder.remoteProtocol.encode(RemoteServerHello(
            protocolVersion: 1,
            features: [RemoteProtocolFeature.quotaSnapshot]
        ))
        controller.handle(RemoteRawWebSocketEvent(
            type: "server.hello",
            requestId: nil,
            payload: legacyHello
        ))
        await controller.publishOnce(socket)
        await controller.publishOnce(socket)

        var quotaPayloads = socket.payloads(for: "quota.snapshot.replace")
        XCTAssertEqual(quotaPayloads.count, 1)
        var providers = try XCTUnwrap(quotaPayloads.last?["providers"] as? [String: Any])
        XCTAssertNil(quotaPayloads.last?["schema_version"])
        XCTAssertNil(providers["grok"], "v1 must not expose Grok to an older Remote")

        let v2Hello = try JSONEncoder.remoteProtocol.encode(RemoteServerHello(
            protocolVersion: 1,
            features: [
                RemoteProtocolFeature.quotaSnapshot,
                RemoteProtocolFeature.openSessionKinds,
                RemoteProtocolFeature.quotaPeriodsV2,
            ]
        ))
        controller.handle(RemoteRawWebSocketEvent(
            type: "server.hello",
            requestId: nil,
            payload: v2Hello
        ))
        await controller.publishOnce(socket)
        await controller.publishOnce(socket)

        quotaPayloads = socket.payloads(for: "quota.snapshot.replace")
        XCTAssertEqual(quotaPayloads.count, 2)
        let v2Payload = try XCTUnwrap(quotaPayloads.last)
        XCTAssertEqual(v2Payload["schema_version"] as? Int, 2)
        providers = try XCTUnwrap(v2Payload["providers"] as? [String: Any])
        XCTAssertEqual(Set(providers.keys), Set(["claude", "codex", "kimi", "grok"]))
        for providerName in ["claude", "codex", "kimi"] {
            let provider = try XCTUnwrap(providers[providerName] as? [String: Any])
            XCTAssertNotNil(provider["five_hour"], providerName)
            XCTAssertNotNil(provider["seven_day"], providerName)
        }
        let grok = try XCTUnwrap(providers["grok"] as? [String: Any])
        let periods = try XCTUnwrap(grok["periods"] as? [[String: Any]])
        XCTAssertEqual(grok["status"] as? String, "available")
        XCTAssertEqual(periods.map { $0["kind"] as? String }, ["monthly", "team_pool"])

        controller.updateQuota(
            snapshot: Self.quotaSnapshotFixture(),
            status: .available,
            freshness: .fresh,
            grokState: .unauthenticated
        )
        await controller.publishOnce(socket)
        await controller.publishOnce(socket)
        quotaPayloads = socket.payloads(for: "quota.snapshot.replace")
        XCTAssertEqual(quotaPayloads.count, 3)
        let abnormalProviders = try XCTUnwrap(
            quotaPayloads.last?["providers"] as? [String: Any]
        )
        let abnormalGrok = try XCTUnwrap(abnormalProviders["grok"] as? [String: Any])
        XCTAssertEqual(abnormalGrok["status"] as? String, "unauthenticated")
        XCTAssertEqual((abnormalGrok["periods"] as? [[String: Any]])?.count, 0)

        controller.handle(RemoteRawWebSocketEvent(
            type: "server.hello",
            requestId: nil,
            payload: legacyHello
        ))
        await controller.publishOnce(socket)
        quotaPayloads = socket.payloads(for: "quota.snapshot.replace")
        XCTAssertEqual(quotaPayloads.count, 4)
        XCTAssertNil(quotaPayloads.last?["schema_version"])
        providers = try XCTUnwrap(quotaPayloads.last?["providers"] as? [String: Any])
        XCTAssertNil(providers["grok"])

        controller.handle(RemoteRawWebSocketEvent(
            type: "server.hello",
            requestId: nil,
            payload: v2Hello
        ))
        await controller.publishOnce(socket)
        await controller.publishOnce(socket)
        quotaPayloads = socket.payloads(for: "quota.snapshot.replace")
        XCTAssertEqual(quotaPayloads.count, 5)
        XCTAssertEqual(quotaPayloads.last?["schema_version"] as? Int, 2)
    }

    @MainActor
    func testServerHelloNegotiatesGrokSessionKindAndCanDowngradeAgain() async throws {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-0000000000C1")!
        let registry = RemoteSessionRegistry(processSnapshot: {
            [
                ProcInfo(pid: 10, ppid: 1, name: "zsh"),
                ProcInfo(pid: 11, ppid: 10, name: "grok"),
            ]
        })
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "",
            foregroundPID: 10,
            visibleText: "grok output"
        ))
        let controller = RemoteController(
            client: FakeRemoteClient(),
            sessionRegistry: registry
        )
        let socket = FakeWebSocket()

        await controller.publishOnce(socket)
        XCTAssertEqual(socket.sessionKinds.last, ["other"])

        let supportedHello = try JSONEncoder.remoteProtocol.encode(RemoteServerHello(
            protocolVersion: 1,
            features: [RemoteProtocolFeature.openSessionKinds]
        ))
        controller.handle(RemoteRawWebSocketEvent(
            type: "server.hello",
            requestId: nil,
            payload: supportedHello
        ))
        await controller.publishOnce(socket)
        XCTAssertEqual(socket.sessionKinds.last, ["grok"])

        let legacyHello = try JSONEncoder.remoteProtocol.encode(RemoteServerHello(
            protocolVersion: 1,
            features: []
        ))
        controller.handle(RemoteRawWebSocketEvent(
            type: "server.hello",
            requestId: nil,
            payload: legacyHello
        ))
        await controller.publishOnce(socket)
        XCTAssertEqual(socket.sessionKinds.last, ["other"])
    }

    @MainActor
    func testReconnectRequiresFreshHelloAndResendsV2QuotaOnlyOnce() async throws {
        let oldSocket = FakeWebSocket()
        let newSocket = FakeWebSocket()
        let controller = RemoteController(
            client: SequencedFakeRemoteClient(sockets: [oldSocket, newSocket])
        )
        controller.updateQuota(
            snapshot: Self.quotaSnapshotFixture(),
            status: .available,
            freshness: .fresh,
            grokState: .available(Self.grokSnapshotFixture())
        )
        var registered = SettingsModel.Remote.defaults
        registered.macDeviceId = "mac_1"
        registered.macAccessToken = "token"
        registered.enabled = true
        controller.apply(settings: registered)
        await waitUntil { oldSocket.sentTypes.contains("session.list.replace") }

        let hello = try JSONEncoder.remoteProtocol.encode(RemoteServerHello(
            protocolVersion: 1,
            features: [
                RemoteProtocolFeature.quotaSnapshot,
                RemoteProtocolFeature.quotaPeriodsV2,
            ]
        ))
        controller.handle(RemoteRawWebSocketEvent(
            type: "server.hello",
            requestId: nil,
            payload: hello
        ))
        await waitUntil { oldSocket.payloads(for: "quota.snapshot.replace").count == 1 }
        await controller.publishOnce(oldSocket)
        XCTAssertEqual(oldSocket.payloads(for: "quota.snapshot.replace").count, 1)

        registered.enabled = false
        controller.apply(settings: registered)
        registered.enabled = true
        controller.apply(settings: registered)
        await waitUntil { newSocket.sentTypes.contains("session.list.replace") }
        XCTAssertTrue(
            newSocket.payloads(for: "quota.snapshot.replace").isEmpty,
            "a new connection must not inherit the old server's feature set"
        )

        controller.handle(RemoteRawWebSocketEvent(
            type: "server.hello",
            requestId: nil,
            payload: hello
        ))
        await waitUntil { newSocket.payloads(for: "quota.snapshot.replace").count == 1 }
        await controller.publishOnce(newSocket)
        XCTAssertEqual(newSocket.payloads(for: "quota.snapshot.replace").count, 1)
        XCTAssertEqual(
            newSocket.payloads(for: "quota.snapshot.replace").last?["schema_version"] as? Int,
            2
        )

        registered.enabled = false
        controller.apply(settings: registered)
    }

    @MainActor
    func testReconnectIgnoresLateServerHelloFromCancelledSocket() async throws {
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-0000000000C2")!
        let registry = RemoteSessionRegistry(processSnapshot: {
            [
                ProcInfo(pid: 10, ppid: 1, name: "zsh"),
                ProcInfo(pid: 11, ppid: 10, name: "grok"),
            ]
        })
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "",
            foregroundPID: 10,
            visibleText: "grok output"
        ))
        let oldSocket = DelayedReceiveWebSocket()
        let newSocket = FakeWebSocket()
        let controller = RemoteController(
            client: SequencedFakeRemoteClient(sockets: [oldSocket, newSocket]),
            sessionRegistry: registry
        )
        controller.updateQuota(
            snapshot: Self.quotaSnapshotFixture(),
            status: .available,
            freshness: .fresh,
            grokState: .available(Self.grokSnapshotFixture())
        )
        var registered = SettingsModel.Remote.defaults
        registered.macDeviceId = "mac_1"
        registered.macAccessToken = "token"
        registered.enabled = true
        controller.apply(settings: registered)
        await oldSocket.waitUntilReceiveStarted()

        registered.enabled = false
        controller.apply(settings: registered)
        registered.enabled = true
        controller.apply(settings: registered)
        await waitUntil { newSocket.sentTypes.contains("session.list.replace") }
        let receivedBeforeStaleHello = controller.receivedEventCountForTesting

        let staleHello = try JSONEncoder.remoteProtocol.encode(RemoteServerHello(
            protocolVersion: 1,
            features: [
                RemoteProtocolFeature.openSessionKinds,
                RemoteProtocolFeature.quotaSnapshot,
                RemoteProtocolFeature.quotaPeriodsV2,
            ]
        ))
        await oldSocket.deliver(RemoteRawWebSocketEvent(
            type: "server.hello",
            requestId: nil,
            payload: staleHello
        ))
        await waitUntil {
            controller.receivedEventCountForTesting > receivedBeforeStaleHello
        }
        await controller.publishOnce(newSocket)

        XCTAssertTrue(
            newSocket.sessionKinds.allSatisfy { $0 == ["other"] },
            "the replacement socket must not inherit feature negotiation from a cancelled socket"
        )
        XCTAssertTrue(
            newSocket.payloads(for: "quota.snapshot.replace").isEmpty,
            "a late v2 hello from the cancelled socket must not enable quota v2"
        )

        registered.enabled = false
        controller.apply(settings: registered)
    }

    @MainActor
    func testReconnectIgnoresLatePingFailureFromCancelledSocket() async {
        let oldSocket = ControllablePingWebSocket()
        let newSocket = ControllablePingWebSocket()
        let controller = RemoteController(
            client: SequencedFakeRemoteClient(sockets: [oldSocket, newSocket]),
            pingIntervalNanoseconds: 0
        )
        var registered = SettingsModel.Remote.defaults
        registered.macDeviceId = "mac_1"
        registered.macAccessToken = "token"
        registered.enabled = true
        registered.keepAlive = false
        controller.apply(settings: registered)
        await oldSocket.waitUntilPingStarted()

        registered.enabled = false
        controller.apply(settings: registered)
        registered.enabled = true
        controller.apply(settings: registered)
        await newSocket.waitUntilPingStarted()
        await waitUntil { newSocket.sentTypes.contains("session.list.replace") }
        let failuresBeforeOldPing = controller.pingFailureCountForTesting

        await oldSocket.failPing()
        await waitUntil {
            controller.pingFailureCountForTesting > failuresBeforeOldPing
        }

        XCTAssertEqual(controller.snapshot.connectionState, .connected)
        XCTAssertFalse(
            newSocket.wasClosed,
            "a cancelled socket's delayed ping failure must not close its replacement"
        )

        registered.enabled = false
        controller.apply(settings: registered)
        await newSocket.failPing()
    }

    @MainActor
    func testSkillListPublishesOnlyAfterServerAdvertisesFeatureAndOnlyOnChange() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("skill-list-controller-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let skillDir = root.appendingPathComponent("home/.agents/skills/demo", isDirectory: true)
        try FileManager.default.createDirectory(at: skillDir, withIntermediateDirectories: true)
        try """
        ---
        name: demo-skill
        description: Demo skill for tests
        ---

        Body.
        """.write(to: skillDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000074")!
        let registry = RemoteSessionRegistry(processSnapshot: {
            [
                ProcInfo(pid: 10, ppid: 1, name: "zsh"),
                ProcInfo(pid: 11, ppid: 10, name: "claude")
            ]
        })
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 10,
            visibleText: "claude screen"
        ))
        let controller = RemoteController(
            client: FakeRemoteClient(),
            sessionRegistry: registry,
            skillScanner: SkillScanner(homeDirectory: root.appendingPathComponent("home", isDirectory: true))
        )
        let socket = FakeWebSocket()

        await controller.publishOnce(socket)
        XCTAssertFalse(socket.sentTypes.contains("skill.list.replace"))

        let hello = try JSONEncoder.remoteProtocol.encode(RemoteServerHello(
            protocolVersion: 1,
            features: [RemoteProtocolFeature.skillList]
        ))
        controller.handle(RemoteRawWebSocketEvent(
            type: "server.hello",
            requestId: nil,
            payload: hello
        ))
        await controller.publishOnce(socket)
        await controller.publishOnce(socket)

        let skillPayloads = socket.payloads(for: "skill.list.replace")
        XCTAssertEqual(skillPayloads.count, 1, "unchanged skill list must not be re-sent every publish tick")
        let bySession = try XCTUnwrap(skillPayloads.last?["skills_by_session"] as? [[String: Any]])
        let entry = try XCTUnwrap(bySession.first)
        XCTAssertEqual(entry["session_id"] as? String, RemoteSessionRegistry.sessionId(for: paneId))
        let skills = try XCTUnwrap(entry["skills"] as? [[String: Any]])
        XCTAssertEqual(skills.map { $0["name"] as? String }, ["demo-skill"])
        XCTAssertEqual(skills.first?["description"] as? String, "Demo skill for tests")
        XCTAssertEqual(
            skills.first?["source"] as? String,
            skillDir.appendingPathComponent("SKILL.md").path
        )
    }

    @MainActor
    private static func aiRegistry(
        paneId: UUID,
        visibleText: String
    ) -> RemoteSessionRegistry {
        let registry = RemoteSessionRegistry(
            processSnapshot: {
                [
                    ProcInfo(pid: 10, ppid: 1, name: "zsh"),
                    ProcInfo(pid: 11, ppid: 10, name: "claude")
                ]
            }
        )
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 10,
            visibleText: visibleText
        ))
        return registry
    }

    private static func quotaSnapshotFixture() -> QuotaSnapshot {
        QuotaSnapshot(
            claude: ClaudeUsageSnapshot(
                fiveHour: ClaudeUsageWindow(usedPercentage: 11),
                sevenDay: ClaudeUsageWindow(usedPercentage: 22)
            ),
            codex: CodexUsageSnapshot(
                sourceFilePath: "/private/codex.jsonl",
                capturedAt: Date(timeIntervalSince1970: 100),
                windows: [
                    CodexUsageWindow(
                        key: "primary",
                        label: "5h",
                        usedPercentage: 33,
                        leftPercentage: 67,
                        windowMinutes: 300,
                        resetsAt: nil
                    ),
                    CodexUsageWindow(
                        key: "secondary",
                        label: "7d",
                        usedPercentage: 44,
                        leftPercentage: 56,
                        windowMinutes: 10_080,
                        resetsAt: nil
                    ),
                ]
            ),
            kimi: KimiUsageSnapshot(
                fiveHour: KimiUsageWindow(usedPercentage: 55),
                sevenDay: KimiUsageWindow(usedPercentage: 66)
            ),
            capturedAt: Date(timeIntervalSince1970: 200)
        )
    }

    private static func grokSnapshotFixture() -> GrokBillingSnapshot {
        GrokBillingSnapshot(
            periods: [
                GrokBillingPeriod(
                    kind: "monthly",
                    usedPercentage: 67,
                    startsAt: Date(timeIntervalSince1970: 300),
                    resetsAt: Date(timeIntervalSince1970: 600)
                ),
                GrokBillingPeriod(
                    kind: "team_pool",
                    usedPercentage: 12,
                    startsAt: nil,
                    resetsAt: nil
                ),
            ],
            observedAt: Date(timeIntervalSince1970: 400),
            isStale: false
        )
    }
}

private final class FakeRemoteClient: RemoteClientProtocol, @unchecked Sendable {
    var lastBaseURL: URL?

    func register(baseURL: URL, deviceLabel: String) async throws -> RemoteRegisterResponse {
        lastBaseURL = baseURL
        return RemoteRegisterResponse(macDeviceId: "mac_fake", macAccessToken: "token_fake", serverTime: "now")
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
    private(set) var sentTypes: [String] = []
    private(set) var sentPayloads: [[String: Any]] = []

    func payloads(for type: String) -> [[String: Any]] {
        zip(sentTypes, sentPayloads).compactMap { sentType, payload in
            sentType == type ? payload : nil
        }
    }

    var sessionKinds: [[String]] {
        payloads(for: "session.list.replace").map { payload in
            let sessions = payload["sessions"] as? [[String: Any]] ?? []
            return sessions.compactMap { $0["kind"] as? String }
        }
    }

    func receive() async throws -> RemoteRawWebSocketEvent {
        try await Task.sleep(nanoseconds: 10_000_000)
        throw CancellationError()
    }

    func send<P: Codable & Equatable>(_ event: RemoteOutboundEvent<P>) async throws {
        let data = try JSONEncoder.remoteProtocol.encode(event)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        sentTypes.append(object?["type"] as? String ?? "")
        sentPayloads.append(object?["payload"] as? [String: Any] ?? [:])
    }

    func sendPing() async throws {}

    func close() {}
}

private final class DelayedReceiveWebSocket: RemoteWebSocket, @unchecked Sendable {
    private let eventLatch = DelayedRemoteEventLatch()
    private let lock = NSLock()
    private var recordedTypes: [String] = []

    func receive() async throws -> RemoteRawWebSocketEvent {
        await eventLatch.next()
    }

    func send<P: Codable & Equatable>(_ event: RemoteOutboundEvent<P>) async throws {
        let data = try JSONEncoder.remoteProtocol.encode(event)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        lock.withLock {
            recordedTypes.append(object?["type"] as? String ?? "")
        }
    }

    func sendPing() async throws {}
    func close() {}

    func waitUntilReceiveStarted() async {
        await eventLatch.waitUntilReceiveStarted()
    }

    func deliver(_ event: RemoteRawWebSocketEvent) async {
        await eventLatch.deliver(event)
    }
}

private actor DelayedRemoteEventLatch {
    private var receiveStarted = false
    private var receiveStartedWaiters: [CheckedContinuation<Void, Never>] = []
    private var pendingEvents: [RemoteRawWebSocketEvent] = []
    private var eventContinuation: CheckedContinuation<RemoteRawWebSocketEvent, Never>?

    func next() async -> RemoteRawWebSocketEvent {
        receiveStarted = true
        receiveStartedWaiters.forEach { $0.resume() }
        receiveStartedWaiters.removeAll()
        if !pendingEvents.isEmpty {
            return pendingEvents.removeFirst()
        }
        return await withCheckedContinuation { continuation in
            eventContinuation = continuation
        }
    }

    func waitUntilReceiveStarted() async {
        guard !receiveStarted else { return }
        await withCheckedContinuation { continuation in
            receiveStartedWaiters.append(continuation)
        }
    }

    func deliver(_ event: RemoteRawWebSocketEvent) {
        if let eventContinuation {
            self.eventContinuation = nil
            eventContinuation.resume(returning: event)
        } else {
            pendingEvents.append(event)
        }
    }
}

private final class ControllablePingWebSocket: RemoteWebSocket, @unchecked Sendable {
    private let pingLatch = ControllablePingLatch()
    private let lock = NSLock()
    private var recordedTypes: [String] = []
    private var recordedClosed = false

    var sentTypes: [String] {
        lock.withLock { recordedTypes }
    }

    var wasClosed: Bool {
        lock.withLock { recordedClosed }
    }

    func receive() async throws -> RemoteRawWebSocketEvent {
        try await Task.sleep(nanoseconds: UInt64.max)
        throw CancellationError()
    }

    func send<P: Codable & Equatable>(_ event: RemoteOutboundEvent<P>) async throws {
        let data = try JSONEncoder.remoteProtocol.encode(event)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        lock.withLock {
            recordedTypes.append(object?["type"] as? String ?? "")
        }
    }

    func sendPing() async throws {
        try await pingLatch.wait()
    }

    func close() {
        lock.withLock {
            recordedClosed = true
        }
    }

    func waitUntilPingStarted() async {
        await pingLatch.waitUntilStarted()
    }

    func failPing() async {
        await pingLatch.fail()
    }
}

private enum ControllablePingError: Error {
    case failed
}

private actor ControllablePingLatch {
    private var started = false
    private var startedWaiters: [CheckedContinuation<Void, Never>] = []
    private var continuation: CheckedContinuation<Void, Error>?

    func wait() async throws {
        started = true
        startedWaiters.forEach { $0.resume() }
        startedWaiters.removeAll()
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { continuation in
            startedWaiters.append(continuation)
        }
    }

    func fail() {
        continuation?.resume(throwing: ControllablePingError.failed)
        continuation = nil
    }
}

private final class MetricsFakeWebSocket: RemoteWebSocket, @unchecked Sendable {
    private let metrics: RemotePublishMetrics
    private let lock = NSLock()
    private var recordedTypes: [String] = []

    var sentTypes: [String] {
        lock.withLock { recordedTypes }
    }

    init(metrics: RemotePublishMetrics) {
        self.metrics = metrics
    }

    func receive() async throws -> RemoteRawWebSocketEvent {
        throw CancellationError()
    }

    func send<P: Codable & Equatable>(_ event: RemoteOutboundEvent<P>) async throws {
        let encode = metrics.begin(.encode)
        let data = try JSONEncoder.remoteProtocol.encode(event)
        metrics.end(encode)

        let socketSend = metrics.begin(.socketSend)
        defer { metrics.end(socketSend) }
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        lock.withLock {
            recordedTypes.append(object?["type"] as? String ?? "")
        }
    }

    func sendPing() async throws {}
    func close() {}
}

private func waitUntil(
    timeout: TimeInterval = 2.0,
    interval: UInt64 = 5_000_000,
    file: StaticString = #file,
    line: UInt = #line,
    _ condition: () -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() >= deadline {
            XCTFail("waitUntil timed out after \(timeout)s", file: file, line: line)
            return
        }
        try? await Task.sleep(nanoseconds: interval)
    }
}

private final class FakeRemoteClientWithSocket: RemoteClientProtocol, @unchecked Sendable {
    let socket: FakeWebSocket

    init(socket: FakeWebSocket) {
        self.socket = socket
    }

    func register(baseURL: URL, deviceLabel: String) async throws -> RemoteRegisterResponse {
        RemoteRegisterResponse(macDeviceId: "mac_fake", macAccessToken: "token_fake", serverTime: "now")
    }

    func createPairingChallenge(baseURL: URL, token: String) async throws -> RemoteCreatePairingChallengeResponse {
        RemoteCreatePairingChallengeResponse(
            challengeId: "pair_fake",
            pairingUrl: "http://localhost:3000/pair/pair_fake?code=nusto_pair_fake",
            expiresAt: "2026-05-04T00:05:00.000Z"
        )
    }

    func approvePairing(baseURL: URL, token: String, challengeId: String, phoneDeviceId: String, label: String) async throws -> RemoteApprovePairingResponse {
        RemoteApprovePairingResponse(bindingId: "bind_fake", status: "approved")
    }

    func rejectPairing(baseURL: URL, token: String, challengeId: String) async throws {}

    func connectMacWebSocket(baseURL: URL, token: String) -> any RemoteWebSocket {
        socket
    }
}

private final class SequencedFakeRemoteClient: RemoteClientProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var sockets: [any RemoteWebSocket]

    init(sockets: [any RemoteWebSocket]) {
        self.sockets = sockets
    }

    func register(baseURL: URL, deviceLabel: String) async throws -> RemoteRegisterResponse {
        RemoteRegisterResponse(macDeviceId: "mac_fake", macAccessToken: "token_fake", serverTime: "now")
    }

    func createPairingChallenge(baseURL: URL, token: String) async throws -> RemoteCreatePairingChallengeResponse {
        throw RemoteClientError.invalidResponse
    }

    func approvePairing(
        baseURL: URL,
        token: String,
        challengeId: String,
        phoneDeviceId: String,
        label: String
    ) async throws -> RemoteApprovePairingResponse {
        throw RemoteClientError.invalidResponse
    }

    func rejectPairing(baseURL: URL, token: String, challengeId: String) async throws {}

    func connectMacWebSocket(baseURL: URL, token: String) -> any RemoteWebSocket {
        lock.withLock { sockets.removeFirst() }
    }
}

private final class SuccessfulBlockingOutputWebSocket: RemoteWebSocket, @unchecked Sendable {
    private let lock = NSLock()
    private let outputSendLatch = OutputSendLatch()
    private var recordedScreenSequences: [Int] = []

    var screenSequences: [Int] {
        lock.withLock { recordedScreenSequences }
    }

    func receive() async throws -> RemoteRawWebSocketEvent {
        try await Task.sleep(nanoseconds: UInt64.max)
        throw CancellationError()
    }

    func send<P: Codable & Equatable>(_ event: RemoteOutboundEvent<P>) async throws {
        let data = try JSONEncoder.remoteProtocol.encode(event)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard object?["type"] as? String == "session.screen.replace" else { return }
        let payload = object?["payload"] as? [String: Any]
        lock.withLock {
            if let sequence = payload?["seq"] as? Int {
                recordedScreenSequences.append(sequence)
            }
        }
        await outputSendLatch.blockAfterStarting()
    }

    func sendPing() async throws {}

    func close() {}

    func waitUntilOutputSendStarted() async {
        await outputSendLatch.waitUntilStarted()
    }

    func resumeOutputSend() async {
        await outputSendLatch.resume()
    }
}

private actor OutputSendLatch {
    private var started = false
    private var released = false
    private var startedWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func blockAfterStarting() async {
        started = true
        let waiters = startedWaiters
        startedWaiters.removeAll()
        waiters.forEach { $0.resume() }
        if released { return }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { continuation in
            startedWaiters.append(continuation)
        }
    }

    func resume() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}

private final class BlockingFirstNormalizer: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private var hasStarted = false
    private var callCount = 0
    private var startedContinuation: CheckedContinuation<Void, Never>?

    func normalize(_ value: String) -> String {
        let shouldBlock = lock.withLock { () -> Bool in
            callCount += 1
            guard callCount == 1 else { return false }
            hasStarted = true
            let continuation = startedContinuation
            startedContinuation = nil
            continuation?.resume()
            return true
        }
        if shouldBlock {
            release.wait()
        }
        return value
    }

    func waitUntilStarted() async {
        await withCheckedContinuation { continuation in
            let shouldResume = lock.withLock { () -> Bool in
                if hasStarted {
                    return true
                }
                startedContinuation = continuation
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func resume() {
        release.signal()
    }
}

private final class BlockingSecondNormalizer: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private let normalized: String
    private var hasStarted = false
    private var callCount = 0
    private var startedContinuation: CheckedContinuation<Void, Never>?

    init(normalized: String) {
        self.normalized = normalized
    }

    func normalize(_ value: String) -> String {
        let shouldBlock = lock.withLock { () -> Bool in
            callCount += 1
            guard callCount == 2 else { return false }
            hasStarted = true
            let continuation = startedContinuation
            startedContinuation = nil
            continuation?.resume()
            return true
        }
        if shouldBlock {
            release.wait()
        }
        return normalized
    }

    func waitUntilStarted() async {
        await withCheckedContinuation { continuation in
            let shouldResume = lock.withLock { () -> Bool in
                if hasStarted {
                    return true
                }
                startedContinuation = continuation
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func resume() {
        release.signal()
    }
}
