import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricTestTime
import FabricWork
import Foundation

/// tuwunel with the fault proxy in front of it and one `GateDevice` of alice, signed in and first acquired: its
/// gate confirmed against the server marker and its keys published. Alice's requests go through the proxy
/// and a `HoldingSender`; peers (nio, other users' raw requests) talk to tuwunel directly. The coordinator and the
/// device share one manual clock (`time`), which only the device's driver moves.
struct GateScenario: Sendable {
    /// The server.
    let server: ScenarioServer
    /// The proxy in front of it for Fabric's requests.
    let proxy: FaultProxy
    /// Fabric's user.
    let alice: TestAccount
    /// The sender of every Fabric request.
    let sender: HoldingSender
    /// Fabric's device.
    let device: GateDevice

    /// The clocks of the coordinator and the device.
    var time: ManualTimeSource {
        device.time
    }

    /// Runs `body` against a fresh server, proxy, coordinator and device, and tears everything down.
    static func with<Result: Sendable>(_ body: @Sendable (GateScenario) async throws -> Result) async throws -> Result {
        let server = try await ScenarioServer.open(.standard)
        let proxy: FaultProxy
        let alice: TestAccount
        do {
            proxy = try await server.proxy(clock: .real)
            alice = try await server.registerUser(prefix: "alice")
        } catch {
            await server.close(retaining: .keep)
            throw error
        }
        let account = try AccountKey("7a7a7a7a7a7a7a7a7a7a7a7a7a7a7a7a")
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let time = ManualTimeSource()
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: homeserver),
                credentials: StaticToken(token: AccessToken(alice.accessToken)),
                transport: URLSessionTransport(appVersion: "test"), time: time.timeSource, spill: .memoryOnly))
        let (observations, network) = AsyncStream.makeStream(of: NetworkObservation.self)
        let result: Swift.Result<Result, any Error> = await withTaskGroup(of: Void.self) { group in
            group.addTask { await coordinator.follow(observations) }
            let result: Swift.Result<Result, any Error>
            var created: GateDevice?
            do {
                let sender = HoldingSender(upstream: coordinator)
                let device = try await GateDevice.create(
                    own: OwnDevice(user: alice.userID, device: alice.deviceID, account: account), homeserver: homeserver, sender: sender, time: time)
                created = device
                let scenario = GateScenario(server: server, proxy: proxy, alice: alice, sender: sender, device: device)
                try await scenario.bringUp()
                result = .success(try await body(scenario))
            } catch {
                result = .failure(error)
            }
            await created?.release()
            network.finish()
            await group.waitForAll()
            return result
        }
        return try await server.close(proxy, after: result)
    }

    /// The first acquisition after login: the bootstrap item confirms the gate and the first upload publishes
    /// the keys. The first sync is left to the test, so its state blocks are complete snapshots.
    private func bringUp() async throws {
        guard case .owned = try await device.acquire() else {
            throw GateDeviceError.custody
        }
        try await device.owner.settle()
    }

    /// One test sync of the current owner.
    @discardableResult
    func sync() async throws -> [UInt8] {
        try await device.owner.sync(position: GateSyncPosition(device: device), clock: device.clock, sender: sender)
    }

    /// Sends `text` encrypted to `room` through the current owner.
    @discardableResult
    func send(_ text: String, to room: RoomId) async throws -> GateSent {
        try await device.owner.send(text, to: room, sender: sender)
    }

    /// Registers another user.
    func register(_ prefix: String) async throws -> TestAccount {
        try await server.registerUser(prefix: prefix)
    }

    /// Starts a nio peer as `account` with the EI peer extensions.
    func nio(_ account: TestAccount) async throws -> NioPeer {
        let extensions = HarnessEnvironment.current.peersDirectory.appending(path: "EI", directoryHint: .isDirectory)
        return try await NioPeer.start(account: account, homeserver: server.serverURL, extensions: [extensions])
    }

    /// A room `peer` creates with encryption, inviting alice; alice joins, Fabric and the peer sync.
    func encryptedRoom(createdBy peer: NioPeer) async throws -> RoomId {
        let room = try await peer.createRoom(name: "gate", encryption: .encrypted, invite: [alice.userID])
        _ = try await server.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: .object(JSONObject())), as: alice
        ).requiring(status: 200..<300, path: "join")
        try await sync()
        try await peer.syncOnce()
        return room
    }

    /// Claims `count` of alice's one-time keys as `account`, oldest upload first (tuwunel hands them out in
    /// upload order), and returns the claimed key IDs.
    @discardableResult
    func claimAliceKeys(_ count: Int, as account: TestAccount) async throws -> [String] {
        var claimed: [String] = []
        for _ in 0..<count {
            let response = try await server.request(
                RawAdminRequest(
                    method: .post, path: "/_matrix/client/v3/keys/claim",
                    body: ["one_time_keys": [JSONKey(alice.userID.rawValue): [JSONKey(alice.deviceID.rawValue): "signed_curve25519"]]]),
                as: account
            ).requiring(status: 200..<300, path: "keys/claim")
            let keys = try response.document().root.member("one_time_keys")[JSONKey(alice.userID.rawValue)]?[JSONKey(alice.deviceID.rawValue)]
            if let entry = try keys?.members().first {
                claimed.append(entry.key.rawValue.replacingOccurrences(of: "signed_curve25519:", with: ""))
            }
        }
        return claimed
    }

    /// The shared marker document as tuwunel holds it, read directly; `nil` when there is none.
    func markerDocument() async throws -> JSONObject? {
        let response = try await server.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/user/\(alice.userID.rawValue)/account_data/\(RollbackMarkerDocument.type)"), as: alice)
        guard response.status != 404 else {
            return nil
        }
        return try JSONObject(json: try response.requiring(status: 200..<300, path: "marker").document().root)
    }

    /// Alice's device's entry in the shared marker document as tuwunel holds it; `nil` when there is none.
    func markerOnServer() async throws -> JSONValue? {
        guard let document = try await markerDocument(), case .present(let entry) = RollbackMarkerDocument.entry(of: alice.deviceID.rawValue, in: document) else {
            return nil
        }
        return .object(entry)
    }

    /// The watermark alice's device's entry names; `nil` when there is none.
    func markerWatermark() async throws -> Int64? {
        guard case .some(.object(let entry)) = try await markerOnServer(), case .some(.number(let watermark)) = entry["watermark"] else {
            return nil
        }
        return try watermark.int64()
    }

    /// Writes alice's device's entry directly on tuwunel, keeping the other entries, as another store of the same
    /// device would.
    func putMarker(_ content: JSONValue) async throws {
        guard case .object(let entry) = content else {
            throw GateDeviceError.notSent("a marker entry is an object")
        }
        let document = RollbackMarkerDocument.setting(entry, for: alice.deviceID.rawValue, in: try await markerDocument() ?? JSONObject()) ?? JSONObject()
        _ = try await server.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/user/\(alice.userID.rawValue)/account_data/\(RollbackMarkerDocument.type)", body: .object(document)),
            as: alice
        ).requiring(status: 200..<300, path: "marker")
    }

    /// Logs alice in on a second device and queues the deletion of that device as the sessions list does
    /// (`account.deleteDevices` on `.serial(.accountSecurity)`); runs the engine until tuwunel's demand for
    /// user-interactive authentication parks it, and returns the parked intent.
    func parkDeletionOfSecondDevice() async throws -> IntentID {
        let localpart = String(alice.userID.rawValue.dropFirst().prefix { $0 != ":" })
        let login = try await server.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(localpart)],
                    "password": .string(alice.password),
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login").document().root
        let second = try login.decode(DeviceId.self, at: "device_id")
        let owner = try device.owner
        let creator = IntentCreator(kinds: owner.kinds)
        let id = IntentID.random()
        try await owner.write { txn throws(StoreFailure) in
            _ = try creator.insert(
                NewIntent<AccountOperationKind<DeleteDevicesOperation>>(
                    id: id, payload: AccountOperationPayload(DeleteDevicesOperation(devices: [second])),
                    key: IdempotencyKey(kind: DeleteDevicesOperation.kindID, natural: id.bytes), source: .internalWork, dependencies: [],
                    trace: TraceID.random()),
                in: &txn)
        }
        guard case .parked(.interactiveAuthRequired) = try await owner.outcome(of: id) else {
            throw GateDeviceError.notSent("the deletion did not park on interactive authentication")
        }
        return id
    }

    /// The proxy log's length now: a mark for `outbound(since:)`.
    func logMark() async throws -> Int {
        try await proxy.log().count
    }

    /// Alice's outbound crypto requests the proxy saw since `mark`: room-event and to-device `PUT`s and key
    /// uploads and claims.
    func outbound(since mark: Int) async throws -> [ProxyLogEntry] {
        try await proxy.log().dropFirst(mark).filter { entry in
            (entry.method == "PUT" && (entry.path.contains("/send/") || entry.path.contains("/sendToDevice/")))
                || (entry.method == "POST" && (entry.path.hasSuffix("/keys/upload") || entry.path.hasSuffix("/keys/claim")))
        }
    }

    /// Alice's marker requests the proxy saw since `mark`.
    func markerRequests(since mark: Int) async throws -> [ProxyLogEntry] {
        try await proxy.log().dropFirst(mark).filter { $0.path.contains("app.fabric.rollback_marker") }
    }
}
