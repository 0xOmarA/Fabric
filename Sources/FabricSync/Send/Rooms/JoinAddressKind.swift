package import FabricAPI
package import FabricCore
package import FabricE2EE
package import FabricJSON
package import FabricStore
package import FabricWork

/// Joins the conversation an address names, by the address itself (`sync.joinAddress`; agent access 15.10, the review
/// of programs and links, 2026-11-17, row 6): `POST /join/{roomAlias}`, which the account's server resolves as it
/// joins, so the address reaches no server before the person allowed the join. `join_conversation` submits it for an
/// address no room the store holds publishes; an address a held room publishes joins that room by ID
/// (`MembershipCommand`), and nothing is looked up before the person's Allow either way.
package struct JoinAddressCommand: CommandPayload {
    /// `sync.joinAddress`.
    package static let kind = CommandKindID("sync.joinAddress")
    /// The first version.
    package static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 1)

    /// The address, as the program gave it.
    package let address: RoomAlias
    /// The servers the program named to join through, after the address's own.
    package let via: [ServerName]

    /// A join of the room `address` names, routed through `via` after the address's own server.
    package init(address: RoomAlias, via: [ServerName]) {
        self.address = address
        self.via = via
    }

    /// Decodes `{"address", "via"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        address = try json.decode(RoomAlias.self, at: "address")
        via = try json.decode([ServerName].self, at: "via")
    }

    /// Encodes `{"address", "via"}`.
    package func jsonValue() -> JSONValue {
        ["address": address.jsonValue(), "via": via.jsonValue()]
    }

    /// The servers the join is routed through: the address's own first, then `via`, each once, at most
    /// `AliasJoin.routeLimit`.
    var route: [ServerName] {
        var route: [ServerName] = []
        for server in [address.server] + via where !route.contains(server) && route.count < AliasJoin.routeLimit {
            route.append(server)
        }
        return route
    }
}

/// The intent of a `JoinAddressCommand`: the command, and the room the server joined once it answered.
package struct JoinAddressPayload: IntentPayload {
    /// The command.
    package let command: JoinAddressCommand
    /// The room the server's answer named; nil until it answered.
    package let room: RoomId?

    /// A payload not yet answered.
    init(command: JoinAddressCommand, room: RoomId? = nil) {
        self.command = command
        self.room = room
    }

    /// Decodes `{"command", "room"?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        command = try json.decode(JoinAddressCommand.self, at: "command")
        room = try json.decodeOptional(RoomId.self, at: "room")
    }

    /// Encodes `{"command", "room"?}`.
    package func jsonValue() -> JSONValue {
        var object: JSONObject = ["command": command.jsonValue()]
        if let room {
            object["room"] = room.jsonValue()
        }
        return .object(object)
    }
}

/// The step of `sync.joinAddress`.
package enum JoinAddressStep: String, IntentStep {
    /// The join request.
    case request
}

/// The server's answer to a join by address: the room it joined, and its `Date`.
package struct JoinAddressAnswer: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// The server's `Date` of the answer.
    package let answeredAt: Knowledge<ServerInstant>
}

/// `sync.joinAddress`: one effect-idempotent request on its own lane (the room is not known until the server answers),
/// the user's own join applied to the store once the server named the room, as `MembershipKind` applies one, and
/// confirmed when the store shows the user joined, else by reading the member event back. A refusal is the server's to
/// state: an address it does not know is `M_NOT_FOUND`, which the operation reports as `address_not_found`.
package struct JoinAddressKind: IntentKind {
    /// `sync.joinAddress`.
    package static let id = IntentKindID("sync.joinAddress")
    /// The user sees it.
    package static let profile = RetryProfile.userVisible
    /// The only step.
    package static let initialStep = JoinAddressStep.request
    /// Held after an hour without a connection, never done by itself (DESIGN 3.12.3).
    package static let userParking = UserParking.mayPark
    /// Held after an hour without a connection, as the person's acts are.
    package static func connectivityBound(on lane: LaneKind) -> ConnectivityBound? {
        ConnectivityBounds.personsAct
    }
    /// Its own lane: the room is not known before the answer.
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// The first version.
    package static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 1)
    /// Kept so the joined room can be read once it succeeded.
    package static let succeededRetention = SucceededRetention.keepForDisplay

    /// The device the request is sent for.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// The versions the account's server advertised, which name the parameter the servers travel under.
    private let versions: any SupportedVersionsReading

    /// A kind sending for `device` through `sender`, routing by the server's advertised `versions`.
    package init(device: OwnDevice, sender: any RequestSender, versions: any SupportedVersionsReading) {
        self.device = device
        self.sender = sender
        self.versions = versions
    }

    /// One effect-idempotent request, observed in the store.
    package func placement(of step: JoinAddressStep) -> StepPlacement {
        .remote(.idempotent, .observation(deadline: .seconds(30)))
    }

    /// Its own lane.
    package func lane(for payload: JoinAddressPayload) -> Lane {
        .independent
    }

    /// No local step.
    package func runLocal(_ step: JoinAddressStep, _ payload: JoinAddressPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<JoinAddressStep, JoinAddressPayload>
    {
        .failed(.localFault)
    }

    /// `POST /join/{roomAlias}`, routed through the address's server and the named ones; the room the server joined.
    package func runRemote(_ step: JoinAddressStep, _ payload: JoinAddressPayload, trace: TraceID) async throws(RemoteFailure) -> JoinAddressAnswer {
        let servers = JoinRouting(servers: payload.command.route, advertised: await versions.supportedVersions())
        do {
            let received = try await sender.send(
                JoinRoom(roomIdOrAlias: .alias(payload.command.address), servers: servers, request: JoinRoomRequest()), scope: device.scope,
                options: SendOptions(trace: trace))
            return JoinAddressAnswer(room: received.value.roomId, answeredAt: received.serverDate)
        } catch {
            throw RemoteFailure(error)
        }
    }

    /// Applies the user's own join to the room the server named at once, then waits for the store to show it.
    package func record(_ step: JoinAddressStep, _ response: JoinAddressAnswer, _ payload: JoinAddressPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<JoinAddressStep, JoinAddressPayload>
    {
        _ = try RoomStateIngest(account: device.user).applyOwnMembership(.joined, room: response.room, in: &txn)
        return .awaitObservation(.request, JoinAddressPayload(command: payload.command, room: response.room))
    }

    /// Every rejection is a real failure.
    package func interpret(_ rejection: ErrorCode, at step: JoinAddressStep) -> RejectionMeaning {
        .failure
    }

    /// Reads the user's own member event back at the observation deadline: present once it says `join`.
    package func verify(_ step: JoinAddressStep, _ payload: JoinAddressPayload, trace: TraceID) async -> VerificationOutcome<JoinAddressAnswer> {
        guard let room = payload.room, let type = try? EventType("m.room.member") else {
            return .absent
        }
        let received: Received<JSONValue>
        do {
            received = try await sender.read(
                GetRoomStateWithKey(roomId: room, eventType: type, stateKey: StateKey(device.user.rawValue), format: nil), scope: device.scope,
                options: ReadOptions(base: SendOptions(trace: trace)))
        } catch .rejected(_, status: 404) {
            return .absent
        } catch {
            return .indeterminate(error.failureClass ?? .outcomeUnknown)
        }
        guard case .object(let content) = received.value, content["membership"] == .string("join") else {
            return .absent
        }
        return .present(JoinAddressAnswer(room: room, answeredAt: received.serverDate))
    }

    /// Observed once the store shows the user joined to the room the server named.
    package func isObserved(_ step: JoinAddressStep, _ payload: JoinAddressPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        guard let room = payload.room, case .interned(let nid) = try snapshot.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot)
        else {
            return .notYet
        }
        return meta.ownMembership == .joined ? .observed : .notYet
    }

    /// The membership changes of the room the server named.
    package func watchedChanges(for step: JoinAddressStep, _ payload: JoinAddressPayload) -> ObservationWatch {
        guard let room = payload.room else {
            return .changes([])
        }
        return .changes([WatchedChange(kind: .membership, scope: .room(room))])
    }

    /// The same request again.
    package func resumption(of step: JoinAddressStep) -> Resumption<JoinAddressStep> {
        .resendCommittedBytes
    }

    /// A join that failed for good waits for the user's retry or cancel, as a room creation's does; it holds no lane.
    package func failing(_ payload: JoinAddressPayload, because reason: TerminalReason, in txn: inout WriteTransaction) throws(StoreFailure)
        -> FailureHandling
    {
        .awaitsUser
    }
}

/// Imports `JoinAddressCommand`: one independent intent.
struct JoinAddressHandler: CommandHandler {
    /// The payload.
    typealias Payload = JoinAddressCommand
    /// Creates the intent; its registry holds `JoinAddressKind`.
    let creator: IntentCreator

    /// Creates the intent.
    func handle(_ command: ImportedCommand<JoinAddressCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try creator.insert(NewIntent<JoinAddressKind>(command: command.context, payload: JoinAddressPayload(command: command.payload)), in: &txn)
    }
}
