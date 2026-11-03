import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The generated endpoints against a real tuwunel: the requests FabricAPI builds are accepted, and the
/// answers decode into FabricAPI's typed models. The counterpart is the server, never Fabric itself: each test is a
/// tenant of the test process's shared server of its configuration (`ScenarioServer`), with users of its own, and
/// names what other tenants can see (an alias) with its tenant's name.
@Suite(.scratchDirectory)
struct EndpointBehaviourTests {
    /// The discovery machine runs against the server: `/versions` first, then the sign-in probes in
    /// parallel, and it ends with a legacy profile whose flows offer a password login.
    @Test func discoveryMachineBehavesAgainstTuwunel() async throws {
        try await ScenarioServer.with(.standard) { server, _ in
            // Arrange
            let executor = try EndpointExecutor(server: server)
            var machine = DiscoveryMachine(input: .url(executor.homeserver))

            // Act
            var step = machine.start()
            var finished: DiscoveryOutcome?
            while finished == nil {
                switch step {
                case .finished(let outcome):
                    finished = outcome
                case .waiting:
                    Issue.record("the machine waits with no request outstanding")
                    return
                case .send(let requests):
                    for request in requests {
                        step = machine.receive(request, try await Self.answer(request, executor: executor))
                    }
                }
            }

            // Assert
            guard case .ready(let profile) = finished, case .legacy(let flows) = profile.auth else {
                Issue.record("discovery ended with \(String(describing: finished))")
                return
            }
            #expect(profile.versions.advertisesSupportedVersion)
            #expect(profile.baseURL == executor.homeserver)
            #expect(flows.flow(of: .password) != nil)
        }
    }

    /// A room's life through the typed endpoints: create, send with a transaction ID (a repeat answers the
    /// same event), state, history, members, tags, account data, receipts, profile, push rules, typing,
    /// redaction and a sync, each answer decoded into its model.
    @Test func roomEndpointsBehaveAgainstTuwunel() async throws {
        try await ScenarioServer.with(.standard) { server, _ in
            // Arrange
            let alice = try await server.registerUser(prefix: "alice")
            let executor = try EndpointExecutor(server: server)
            let content = JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: "hello from fabric")])

            // Act
            let room = try await executor.expect(CreateRoom(request: CreateRoomRequest(name: "Behaviour", preset: .privateChat)), as: alice).roomId
            let transaction = TransactionId.generate()
            let sent = try await executor.expect(
                SendMessage(roomId: room, eventType: try EventType("m.room.message"), txnId: transaction, content: content), as: alice)
            let resent = try await executor.expect(
                SendMessage(roomId: room, eventType: try EventType("m.room.message"), txnId: transaction, content: content), as: alice)
            _ = try await executor.expect(
                SetRoomStateWithKey(
                    roomId: room, eventType: try EventType("m.room.topic"), stateKey: StateKey(""),
                    content: JSONObject(members: [JSONObject.Member(key: "topic", value: "Fabric behaviour")])), as: alice)
            let history = try await executor.expect(GetRoomEvents(roomId: room, dir: .b, limit: 20), as: alice)
            let members = try await executor.expect(GetJoinedMembersByRoom(roomId: room), as: alice)
            _ = try await executor.expect(
                SetRoomTag(userId: alice.userID, roomId: room, tag: "m.favourite", request: RoomTagEntry(order: .number(try JSONNumber("0.25")))), as: alice)
            let tags = try await executor.expect(GetRoomTags(userId: alice.userID, roomId: room), as: alice)
            _ = try await executor.expect(
                SetAccountData(
                    userId: alice.userID, type: "org.fabric.test", content: JSONObject(members: [JSONObject.Member(key: "answer", value: 42)])),
                as: alice)
            let accountData = try await executor.expect(GetAccountData(userId: alice.userID, type: "org.fabric.test"), as: alice)
            _ = try await executor.expect(PostReceipt(roomId: room, receiptType: .mRead, eventId: sent.eventId), as: alice)
            _ = try await executor.expect(
                SetProfileField(
                    userId: alice.userID, keyName: "displayname",
                    content: JSONObject(members: [JSONObject.Member(key: "displayname", value: "Alice Fabric")])), as: alice)
            let profile = try await executor.expect(GetUserProfile(userId: alice.userID), as: alice)
            let pushRules = try await executor.expect(GetPushRules(), as: alice)
            _ = try await executor.expect(
                SetTyping(userId: alice.userID, roomId: room, request: SetTypingRequest(typing: true, timeout: 5_000)), as: alice)
            let redaction = try await executor.expect(
                RedactEvent(roomId: room, eventId: sent.eventId, txnId: TransactionId.generate()), as: alice)
            let joined = try await executor.expect(GetJoinedRooms(), as: alice)
            let sync = try await executor.expect(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), as: alice)
            let syncDocument = try JSONDocument.parse(try ResponseDecoding.bytes(of: sync.body))
            let state = try await executor.expect(GetRoomState(roomId: room), as: alice)

            // Assert
            #expect(resent.eventId == sent.eventId)
            let eventIds = history.chunk.compactMap { received -> EventId? in
                guard case .valid(let event, _) = received.event else {
                    return nil
                }
                return event.eventId
            }
            #expect(eventIds.contains(sent.eventId))
            #expect(members.joined?.entries.keys.contains(JSONKey(alice.userID.rawValue)) == true)
            #expect(tags.tags?.entries[JSONKey("m.favourite")] != nil)
            #expect(accountData.jsonValue() == .object(JSONObject(members: [JSONObject.Member(key: "answer", value: 42)])))
            #expect(profile.displayname == "Alice Fabric")
            #expect(!(pushRules.global.override ?? []).isEmpty)
            #expect(redaction.eventId != sent.eventId)
            #expect(joined.joinedRooms.contains(room))
            #expect(try syncDocument.root.member("next_batch").string().isEmpty == false)
            #expect(try syncDocument.root.member("rooms").member("join").member(JSONKey(room.rawValue)).kind == .object)
            #expect(state.contains { received in
                if case .valid(let event, _) = received.event { event.type.rawValue == "m.room.topic" } else { false }
            })
        }
    }

    /// The legacy password login answers with the typed response, and deleting a second device walks the
    /// UIA exchange of the model: the 401 decodes into a challenge, the planner picks the password stage, a
    /// wrong password is rejected with the stage error, and the right one completes the deletion.
    @Test func loginAndUiaBehaveAgainstTuwunel() async throws {
        try await ScenarioServer.with(.standard) { server, _ in
            // Arrange
            let alice = try await server.registerUser(prefix: "alice")
            let executor = try EndpointExecutor(server: server)
            let identifier = UserIdentifier.user(alice.userID.rawValue)

            // Act
            let second = try await executor.expect(
                Login(
                    request: LoginRequest(
                        type: .password, identifier: identifier, password: Passphrase(alice.password),
                        initialDeviceDisplayName: "Second device", refreshToken: false)))
            let before = try await executor.expect(GetDevices(), as: alice)
            let attempt = try await executor.send(DeleteDevice(deviceId: second.deviceId), as: alice)
            let challenge = try attempt.challenge()
            let step = UIAPlanner.next(
                for: challenge, supported: .fabric, context: UIAContext(homeserver: executor.homeserver, user: identifier))
            let wrong = try await executor.send(
                DeleteDevice(
                    deviceId: second.deviceId,
                    request: DeleteDeviceRequest(
                        auth: UIAAuthData(session: challenge.session, stage: .password(identifier: identifier, password: Passphrase("wrong"))))),
                as: alice)
            _ = try await executor.expect(
                DeleteDevice(
                    deviceId: second.deviceId,
                    request: DeleteDeviceRequest(
                        auth: UIAAuthData(session: challenge.session, stage: .password(identifier: identifier, password: Passphrase(alice.password))))),
                as: alice)
            let after = try await executor.expect(GetDevices(), as: alice)

            // Assert
            #expect(second.deviceId != alice.deviceID)
            #expect(Set((before.devices ?? []).map(\.deviceId)) == [alice.deviceID, second.deviceId])
            #expect(attempt.response.status == 401)
            #expect(challenge.flows.contains { $0.stages == [.password] })
            #expect(step == .collectPassword(identifier))
            #expect(wrong.response.status == 401)
            #expect(try wrong.challenge().stageError == .rejected(.forbidden))
            #expect((after.devices ?? []).map(\.deviceId) == [alice.deviceID])
        }
    }

    /// Media through the locator's endpoints: a created ID, bytes streamed from a staged file to it, the
    /// authenticated download that returns the same bytes with the declared type, the direct upload and the
    /// upload limit.
    @Test func mediaEndpointsBehaveAgainstTuwunel() async throws {
        try await ScenarioServer.with(.standard) { server, _ in
            // Arrange
            let alice = try await server.registerUser(prefix: "alice")
            let executor = try EndpointExecutor(server: server)
            let locator = MediaLocator(generation: .authenticated)
            let bytes = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            let file = try TestScratch.newFolder(named: "api").appending(path: "blob.bin", directoryHint: .notDirectory)
            try bytes.write(to: file)
            let staged = StagedFile(url: file, byteCount: UInt64(bytes.count), contentType: "application/octet-stream")

            // Act
            let created = try await executor.expect(locator.create(), as: alice).contentUri
            _ = try await executor.expect(locator.upload(created, staged, .named("blob.bin")), as: alice)
            let download = locator.download(created, name: .serverChoice)
            let fetched = try await executor.send(
                GetContentAuthed(serverName: created.server, mediaId: created.mediaId), as: alice)
            let direct = try await executor.expect(locator.uploadDirect(staged, .named("direct.bin")), as: alice).contentUri
            let config = try await executor.expect(GetConfigAuthed(), as: alice)

            // Assert
            #expect(download.path.encoded == "/_matrix/client/v1/media/download/\(created.server.rawValue)/\(created.mediaId)")
            guard case .memory(let received) = fetched.response.body else {
                Issue.record("the download did not arrive in memory")
                return
            }
            #expect(Data(received) == bytes)
            #expect(fetched.response.status == 200)
            #expect(direct != created)
            #expect(config.uploadSize.map { $0 > 0 } ?? true)
        }
    }

    /// Error answers decode into typed kinds: a missing alias (the tenant's own name, which no test creates) is
    /// `M_NOT_FOUND`, a token the server does not
    /// know is `M_UNKNOWN_TOKEN` with the default `soft_logout`, and a send to a room the user is not in is
    /// `M_FORBIDDEN`.
    @Test func errorAnswersBehaveAgainstTuwunel() async throws {
        try await ScenarioServer.with(.standard) { server, _ in
            // Arrange
            let alice = try await server.registerUser(prefix: "alice")
            let bob = try await server.registerUser(prefix: "bob")
            let executor = try EndpointExecutor(server: server)
            let bogus = TestAccount(userID: alice.userID, deviceID: alice.deviceID, accessToken: "not-a-token", password: "")
            let bobsRoom = try await executor.expect(CreateRoom(request: CreateRoomRequest(preset: .privateChat)), as: bob).roomId

            // Act
            let missing = try await executor.send(
                GetRoomIdByAlias(roomAlias: try RoomAlias("#\(server.name("nowhere")):\(server.serverName)")), as: alice)
            let unknownToken = try await executor.send(GetTokenOwner(), as: bogus)
            let stranger = try await executor.send(
                SendMessage(
                    roomId: bobsRoom, eventType: try EventType("m.room.message"), txnId: TransactionId.generate(),
                    content: JSONObject(members: [JSONObject.Member(key: "body", value: "x"), JSONObject.Member(key: "msgtype", value: "m.text")])),
                as: alice)

            // Assert
            #expect(missing.response.status == 404)
            #expect(try missing.errorBody().kind == .notFound)
            #expect(unknownToken.response.status == 401)
            #expect(try unknownToken.errorBody().kind == .unknownToken(.hard))
            #expect(stranger.response.status == 403)
            #expect(try stranger.errorBody().kind == .forbidden)
        }
    }

    /// Refresh tokens through the typed models: a login that asks for one gets a token pair with its lifetime, the
    /// refresh endpoint answers at once with a rotated pair whose access token works and the old one's does not
    /// (tuwunel's own rotation, no lifetime waited for), and a token past its lifetime is `M_UNKNOWN_TOKEN` with
    /// `soft_logout` as the server words it, here the proxy listener's emulation of tuwunel's answer
    /// (`FaultProxy.expireAccessToken`), which `/refresh` passes as the spec exempts it.
    @Test func refreshRotationAndProxyExpiryBehaveAgainstTuwunel() async throws {
        let tokens = TokenPolicy.shortLived(access: .seconds(3_600), refresh: .seconds(3_600), grace: .zero, expiredRefresh: .softLogout)
        try await ScenarioServer.with(ServerConfiguration(tokens: tokens), proxyClock: .virtual) { server, proxy in
            // Arrange
            let alice = try await server.registerUser(prefix: "alice")
            let executor = try EndpointExecutor(base: proxy.url)
            let login = try await executor.expect(
                Login(
                    request: LoginRequest(
                        type: .password, identifier: .user(alice.userID.rawValue), password: Passphrase(alice.password), refreshToken: true)))
            let session = TestAccount(
                userID: login.userId, deviceID: login.deviceId, accessToken: login.accessToken.revealForAuthorizationHeader(), password: "")
            let fresh = try await executor.send(GetTokenOwner(), as: session)

            // Act
            try await proxy.expireAccessToken(session.accessToken, logout: .soft)
            let expired = try await executor.send(GetTokenOwner(), as: session)
            let refreshed = try await executor.expect(Refresh(request: RefreshRequest(refreshToken: try #require(login.refreshToken))))
            let rotated = TestAccount(
                userID: login.userId, deviceID: login.deviceId, accessToken: refreshed.accessToken.revealForAuthorizationHeader(), password: "")
            let after = try await executor.send(GetTokenOwner(), as: rotated)
            let replaced = try await HarnessHTTP(baseURL: server.serverURL).send(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), bearer: session.accessToken)

            // Assert
            #expect(login.expiresInMs.map { $0 > 0 && $0 <= 3_600_000 } == true)
            #expect(login.refreshToken != nil)
            #expect(fresh.response.status == 200)
            #expect(expired.response.status == 401)
            #expect(try expired.errorBody().kind == .unknownToken(.soft))
            #expect(refreshed.accessToken != login.accessToken)
            #expect(refreshed.refreshToken != login.refreshToken)
            #expect(refreshed.expiresInMs.map { $0 > 0 } == true)
            #expect(after.response.status == 200)
            #expect(try GetTokenOwner.decode(after.response).userId == alice.userID)
            #expect(replaced.status == 401)
        }
    }

    /// The OAuth models against tuwunel's native OAuth server: discovery ends with OAuth metadata, Fabric's
    /// client metadata registers, the device grant answers a code that is pending until the user approves,
    /// a refresh token the server never issued is `invalid_grant`, and the authorisation URL of an attempt
    /// is accepted by the authorisation endpoint.
    @Test func oauthEndpointsBehaveAgainstTuwunel() async throws {
        try await ScenarioServer.with(ServerConfiguration(listening: .reserved, oauth: .native)) { server, _ in
            // Arrange
            let executor = try EndpointExecutor(server: server)
            var machine = DiscoveryMachine(input: .url(executor.homeserver))
            var step = machine.start()
            var outcome: DiscoveryOutcome?
            while outcome == nil {
                switch step {
                case .finished(let finished):
                    outcome = finished
                case .waiting:
                    Issue.record("the machine waits with no request outstanding")
                    return
                case .send(let requests):
                    for request in requests {
                        step = machine.receive(request, try await Self.answer(request, executor: executor))
                    }
                }
            }
            guard case .ready(let profile) = outcome, case .oauth(let metadata, _) = profile.auth,
                let registration = metadata.registrationEndpoint
            else {
                Issue.record("discovery did not find OAuth: \(String(describing: outcome))")
                return
            }

            // Act
            let client = try await executor.expect(
                OAuthRegister(endpoint: registration, metadata: .fabric(channel: .release)))
            let refresh = try await executor.send(
                OAuthToken(
                    endpoint: metadata.tokenEndpoint,
                    request: OAuthTokenRequest(clientId: client.clientId, grant: .refreshToken(RefreshToken("never-issued")))))
            var device: DeviceAuthorizationResponse?
            var pending: Exchange<OAuthToken>?
            if let endpoint = metadata.deviceAuthorizationEndpoint {
                let scope = OAuthScope.matrix(deviceId: try DeviceId("ABCDEFGHIJ"))
                device = try await executor.expect(
                    OAuthDeviceAuthorization(endpoint: endpoint, request: DeviceAuthorizationRequest(clientId: client.clientId, scope: scope)))
                pending = try await executor.send(
                    OAuthToken(
                        endpoint: metadata.tokenEndpoint,
                        request: OAuthTokenRequest(clientId: client.clientId, grant: .deviceCode(try #require(device).deviceCode))))
            }
            let attempt = try AuthorizationAttempt.begin(
                metadata: metadata, clientId: client.clientId, redirectURI: OAuthRedirect.oauthCallback(channel: .release),
                deviceId: try DeviceId("KLMNOPQRST"), intent: .signIn)
            let authorization = try await EndpointExecutor.status(of: attempt.url)

            // Assert
            #expect(!client.clientId.isEmpty)
            #expect(refresh.response.status == 400)
            #expect(try OAuthErrorBody(json: try JSONDocument.parse(try ResponseDecoding.bytes(of: refresh.response.body)).root).error == .invalidGrant)
            #expect(metadata.supportsDeviceGrant)
            if let device, let pending {
                #expect(!device.userCode.isEmpty)
                #expect(pending.response.status == 400)
                #expect(try OAuthErrorBody(json: try JSONDocument.parse(try ResponseDecoding.bytes(of: pending.response.body)).root).error == .authorizationPending)
            }
            #expect(authorization < 400, "the authorisation endpoint answered \(authorization)")
        }
    }

    /// Runs one discovery request and returns what the machine is fed: the decoded answer, or the failure
    /// of an error status read from the Matrix error body.
    private static func answer(_ request: DiscoveryRequest, executor: EndpointExecutor) async throws -> Result<DiscoveryResponse, NetworkFailure> {
        switch request {
        case .wellKnown:
            return .failure(.rejected(.unrecognized, status: 404))
        case .versions:
            return try await decode(GetVersions(), executor: executor, wrap: DiscoveryResponse.versions)
        case .authMetadata:
            return try await decode(GetAuthMetadata(), executor: executor, wrap: DiscoveryResponse.authMetadata)
        case .loginFlows:
            return try await decode(GetLoginFlows(), executor: executor, wrap: DiscoveryResponse.loginFlows)
        case .identityStatus:
            return .failure(.connectivity(.refused))
        }
    }

    /// Sends `endpoint`, wraps a 2xx answer, and turns any other status into the failure its body names.
    private static func decode<E: Endpoint>(
        _ endpoint: E, executor: EndpointExecutor, wrap: (E.Response) -> DiscoveryResponse
    ) async throws -> Result<DiscoveryResponse, NetworkFailure> {
        let exchange = try await executor.send(endpoint)
        guard (200..<300).contains(exchange.response.status) else {
            let kind = (try? exchange.errorBody().kind) ?? .noMatrixBody
            return .failure(.rejected(kind, status: exchange.response.status))
        }
        return .success(wrap(try E.decode(exchange.response)))
    }
}
