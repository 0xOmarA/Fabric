package import FabricAPI
package import FabricCore
package import FabricE2EE
package import FabricJSON
package import FabricStore
package import FabricWork
internal import Foundation
internal import os

/// The steps `sync.createRoom` and `sync.openDM` share (DC 12.1, 9.5, backbone 4.5, D11).
///
/// `prepare` enters `create` in the engine that will post the request. Only that transition proves the first
/// attempt is fresh. A recovered `create` still checks for a lost response before sending, including on older
/// records that started directly at `create`.
///
/// `create` posts the request, whose `creation_content` carries `app.fabric.idempotency_key` (16 random bytes,
/// base64). `POST /createRoom` is not idempotent, so after an unknown outcome the engine reads back first: a
/// joined room whose `m.room.create` carries the key is the room the lost response named, and no second room is
/// created (BB-A19). `settle` queues, for a direct chat, the `m.direct` edit that lists it (DC 9.5, 13), for a
/// direct chat created to verify its user, this device's verification request on the room's verification lane
/// (EI 1.24), and for a room created inside a space, the space's `m.space.child` edit that lists it (DC 9.6, 13;
/// CR-W12-98), each in the transaction that records the room, so none is lost to a quit or a form that stopped
/// waiting; then it waits until sync placed the user's join in the store (DC 9.4: the creation's observation step).
/// A room created with `m.room.encryption` in `initial_state` is recorded as expected encrypted in that same
/// transaction, before anything is queued into it (`ExpectedEncryption`), so neither a sync answered while the server
/// was still creating the room nor a quit before the first sync lets a message into it go out in clear.
/// The request's send waits for the same join and for the room's encryption and members before it leaves
/// (DC 12.4), so it is sent only into a direct chat confirmed in room state (element-web#23819). A server writes the
/// creator's join before the `initial_state` events and the invitations after them, so the join alone does not make
/// the room's state complete: a message into a room created encrypted also waits until its `m.room.encryption` and the
/// member event of every user the creation invited are stored (`SendGate`), and is then encrypted for the invitee
/// (C35). The
/// intent is kept for display after success, so the producer reads the created room from it
/// (`RoomCreations.room(of:in:)`) after its handle resolved.
struct RoomCreationSteps: Sendable {
    /// The device the requests are sent for.
    let device: OwnDevice
    /// The request coordinator.
    let sender: any RequestSender
    /// Queues the `m.direct` edit; its registry holds the shared-document edit kinds.
    let documents: SharedDocumentImport
    /// Creates the verification request's send; its registry holds `SendRoomEventKind`.
    let sends: IntentCreator
    /// The account's identity session, for a room created with addresses.
    let identity: IdentityReach

    /// The name of the key's member in `creation_content`.
    static let keyMember: JSONKey = "app.fabric.idempotency_key"

    /// `create` is the non-idempotent request; `settle` is local.
    func placement(of step: RoomCreationStep) -> StepPlacement {
        switch step {
        case .prepare: .local(.freezesRequest)
        case .create: .remote(.requiresVerification, .response)
        case .settle: .local(.ordinary)
        }
    }

    /// `settle`: the `m.direct` edit and, for a verification, the request's send; then the wait for the join in
    /// the store.
    func runLocal(_ step: RoomCreationStep, _ payload: RoomCreationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RoomCreationStep, RoomCreationPayload>
    {
        if case .prepare = step, case .requested = payload.stage {
            return .next(.create, payload)
        }
        guard case .settle = step, case .created(let room) = payload.stage else {
            return .failed(.localFault)
        }
        if Self.asksEncryption(payload.request) {
            try ExpectedEncryption.expect(
                room, nid: try txn.intern(room), source: .createdWithInitialState, invitees: payload.request.invite ?? [], in: &txn)
        }
        switch payload.purpose {
        case .room:
            if let message = payload.firstMessage {
                try FirstMessageSends(creator: sends).queue(message, in: room, in: &txn)
            }
        case .roomInSpace(let space):
            guard try placeChild(room, in: space, in: &txn) else {
                return .failed(.localFault)
            }
            if let message = payload.firstMessage {
                try FirstMessageSends(creator: sends).queue(message, in: room, in: &txn)
            }
        case .direct(let user):
            guard try listDirect(user, room: room, in: &txn) else {
                return .failed(.localFault)
            }
            if let message = payload.firstMessage {
                try FirstMessageSends(creator: sends).queue(message, in: room, in: &txn)
            }
        case .verificationRequest(let user, let content):
            guard try listDirect(user, room: room, in: &txn) else {
                return .failed(.localFault)
            }
            try VerificationRoomSends.queue(
                try VerificationRoomSends.requestType, content: content, send: .request(to: user), room: room, creator: sends, in: &txn)
        }
        return .awaitObservation(.settle, payload)
    }

    /// Whether `request` creates the room encrypted: an `m.room.encryption` with state key `""` in `initial_state` that
    /// names an algorithm.
    static func asksEncryption(_ request: CreateRoomRequest) -> Bool {
        (request.initialState ?? []).contains { state in
            guard state.type == "m.room.encryption", (state.stateKey ?? "").isEmpty, case .string = state.content["algorithm"] else {
                return false
            }
            return true
        }
    }

    /// Queues the `m.direct` edit listing `room` for `user`; false when the edit cannot be built.
    private func listDirect(_ user: UserId, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        let edit: KeyedDocumentEdit
        do {
            edit = try KeyedDocumentEdit(.direct(.add(user, room)))
        } catch {
            return false
        }
        _ = try documents.enqueue(edit, intent: NewEditIntent(id: IntentID.random(), source: .internalWork, trace: TraceID.random()), in: &txn)
        return true
    }

    /// Queues the edit of `space`'s `m.space.child` that lists `room` through the account's own server, the only server
    /// in a room just created (`SpacePlacement`'s `via` rule), on the space's document lane; false when the edit cannot
    /// be built.
    private func placeChild(_ room: RoomId, in space: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        let edit: KeyedDocumentEdit
        do {
            let fields = try SpaceChildFields(via: [device.user.server], order: nil, suggestion: .notSuggested)
            edit = try KeyedDocumentEdit(.spaceChild(space: space, child: room, .set(fields)))
        } catch {
            return false
        }
        _ = try documents.enqueue(edit, intent: NewEditIntent(id: IntentID.random(), source: .internalWork, trace: TraceID.random()), in: &txn)
        return true
    }

    /// Observed once the store shows the user joined to the created room.
    func isObserved(_ payload: RoomCreationPayload, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ObservationState {
        guard case .created(let room) = payload.stage, case .interned(let nid) = try snapshot.lookup(room),
            case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot), meta.ownMembership == .joined
        else {
            return .notYet
        }
        return .observed
    }

    /// Membership changes of the created room re-check the observation.
    func watchedChanges(_ payload: RoomCreationPayload) -> ObservationWatch {
        guard case .created(let room) = payload.stage else {
            return .everyCommit
        }
        return .changes([WatchedChange(kind: .membership, scope: .room(room))])
    }

    /// `POST /createRoom`.
    func runRemote(_ step: RoomCreationStep, _ payload: RoomCreationPayload, trace: TraceID) async throws(RemoteFailure) -> RoomId {
        guard case .create = step else {
            throw .classified(.localFault)
        }
        try await checkInvitee(of: payload, trace: trace)
        let request = try await requestWithAddresses(payload, trace: trace)
        let room: RoomId
        do {
            room = try await sender.send(CreateRoom(request: request), scope: device.scope, options: SendOptions(trace: trace)).value.roomId
        } catch {
            throw RemoteFailure(error)
        }
        if case .fail = RoomCreationCrashPoints.afterCreateBeforeRecord.reach() {
            throw .classified(.ownershipLost)
        }
        return room
    }

    /// For a direct chat that asks it (`checksInvitee`, an agent's `message_person` after the person's Allow), the
    /// person's profile first: a server that says the person does not exist (`M_NOT_FOUND`) ends the creation with that
    /// refusal before any room is made; any other answer, an unreachable server included, does not block it (the review
    /// of programs and links, 2026-11-17, row 7: the look-up used to run before the Allow, in the tool's plan).
    private func checkInvitee(of payload: RoomCreationPayload, trace: TraceID) async throws(RemoteFailure) {
        guard payload.checksInvitee, case .direct(let user) = payload.purpose else {
            return
        }
        do {
            _ = try await sender.read(GetUserProfile(userId: user), scope: device.scope, options: ReadOptions(base: SendOptions(trace: trace)))
        } catch .rejected(.notFound, let status) {
            throw RemoteFailure(.rejected(.notFound, status: status))
        } catch {
            return
        }
    }

    /// The stored request, with an `invite_3pid` object per address invitee built with the identity session's
    /// credentials (the identity server each address was looked up at must be the session's); the request itself when
    /// the creation invites nobody by address.
    private func requestWithAddresses(_ payload: RoomCreationPayload, trace: TraceID) async throws(RemoteFailure) -> CreateRoomRequest {
        guard let first = payload.thirdParty.first else {
            return payload.request
        }
        let credentials = try await IdentityInviteCredentials.credentials(for: first.identityServer, from: identity, trace: trace)
        guard payload.thirdParty.allSatisfy({ $0.identityServer == credentials.server }) else {
            guard let changed = try? ErrorCode(IdentityRefusal.identityServerChanged) else {
                throw .classified(.localFault)
            }
            throw .rejected(changed)
        }
        let request = payload.request
        return CreateRoomRequest(
            visibility: request.visibility, roomAliasName: request.roomAliasName, name: request.name, topic: request.topic, invite: request.invite,
            invite3pid: payload.thirdParty.map { $0.request(with: credentials) }, roomVersion: request.roomVersion,
            creationContent: request.creationContent, initialState: request.initialState, preset: request.preset, isDirect: request.isDirect,
            powerLevelContentOverride: request.powerLevelContentOverride, extensions: request.extensions)
    }

    /// The created room goes to `settle`.
    func record(_ step: RoomCreationStep, _ response: RoomId, _ payload: RoomCreationPayload) -> StepResult<RoomCreationStep, RoomCreationPayload> {
        .next(.settle, payload.created(response))
    }

    /// Looks for a joined room whose `m.room.create` carries the key: present when one does, absent when none
    /// does, indeterminate when the server could not be asked.
    func verify(_ payload: RoomCreationPayload, trace: TraceID) async -> VerificationOutcome<RoomId> {
        let options = ReadOptions(base: SendOptions(trace: trace))
        let joined: [RoomId]
        do {
            joined = try await sender.read(GetJoinedRooms(), scope: device.scope, options: options).value.joinedRooms
        } catch .rejected(.guestAccessForbidden, _) {
            // A guest's coordinator refuses `/joined_rooms` and `/createRoom` alike before sending (DC 9.10), so no
            // room was created: the create step runs again and ends with its own typed refusal.
            return .absent
        } catch {
            return .indeterminate(error.failureClass ?? .outcomeUnknown)
        }
        guard let createType = try? EventType("m.room.create") else {
            return .indeterminate(.localFault)
        }
        for room in joined {
            let content: Received<JSONValue>
            do {
                content = try await sender.read(
                    GetRoomStateWithKey(roomId: room, eventType: createType, stateKey: StateKey(""), format: nil), scope: device.scope, options: options)
            } catch .rejected {
                continue
            } catch {
                return .indeterminate(error.failureClass ?? .outcomeUnknown)
            }
            if case .object(let object) = content.value, object[Self.keyMember] == .string(payload.key) {
                Log.sync.info("a room creation whose response was lost was found by its idempotency key")
                return .present(room)
            }
        }
        return .absent
    }
}

/// The crash point of the room-creation kinds (DC 20.3; armed only in debug builds).
enum RoomCreationCrashPoints {
    /// After the server created the room, before the creation's recording commits: the owner's run ends as a lost lease
    /// would, and the next one reads the room back by its idempotency key instead of creating a second one.
    static let afterCreateBeforeRecord = CrashPoint("room.afterCreateBeforeRecord")
}

/// The steps of the room-creation kinds.
package enum RoomCreationStep: String, IntentStep {
    /// Commit the transition to the first attempt before the request can leave.
    case prepare
    /// `POST /createRoom`.
    case create
    /// The join and, for a direct chat, the `m.direct` edit; for a room inside a space, the space's child edit.
    case settle
}

/// What a room creation is for.
///
/// JSON form `"room"`, `{"inSpace": space}`, `{"direct": user}`, or `{"direct": user, "verificationRequest": content}`.
package enum RoomCreationPurpose: Sendable, Hashable, JSONCodable {
    /// A room the user composed.
    case room
    /// A room the user composed inside this space, which lists it as a child once it exists (CR-W12-98).
    case roomInSpace(RoomId)
    /// A direct chat with this user.
    case direct(UserId)
    /// A direct chat with this user, created to send this device's in-room verification request (EI 1.24) with
    /// this `m.room.message` content once the room exists.
    case verificationRequest(to: UserId, content: JSONObject)

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch json.kind {
        case .string:
            guard try json.string() == "room" else {
                throw SendText.violation("sync.createRoom.purpose")
            }
            self = .room
        default:
            if json["inSpace"] != nil {
                self = .roomInSpace(try json.decode(RoomId.self, at: "inSpace"))
                return
            }
            let user = try json.decode(UserId.self, at: "direct")
            guard let request = json["verificationRequest"] else {
                self = .direct(user)
                return
            }
            guard case .object(let content) = try request.value() else {
                throw SendText.violation("sync.createRoom.verificationRequest")
            }
            self = .verificationRequest(to: user, content: content)
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .room: "room"
        case .roomInSpace(let space): ["inSpace": space.jsonValue()]
        case .direct(let user): ["direct": user.jsonValue()]
        case .verificationRequest(let user, let content): ["direct": user.jsonValue(), "verificationRequest": .object(content)]
        }
    }
}

/// Whether the room exists yet.
package enum RoomCreationStage: Sendable, Hashable {
    /// Requested, not answered.
    case requested
    /// Created: this room.
    case created(RoomId)
}

/// The persisted state of one room creation: the request with its key, the people invited by address, the purpose and
/// the stage.
///
/// JSON form `{"request", "key", "thirdParty"?, "purpose", "message"?, "checksInvitee"?, "room": null | id}`. The stored request never holds
/// an `invite_3pid`: its objects carry an identity token, so they are built from `thirdParty` when the request is made.
/// `message` is the room's first message (a direct chat's, `OpenDMCommand` version 2, or a group's from New Message,
/// `CreateRoomCommand` version 3), which `settle` queues.
package struct RoomCreationPayload: IntentPayload {
    /// The request, its `creation_content` carrying the key, without `invite_3pid`.
    package let request: CreateRoomRequest
    /// The people invited by email address or phone number.
    package let thirdParty: [ThirdPartyInvitee]
    /// The idempotency key's text.
    package let key: String
    /// What the room is for.
    package let purpose: RoomCreationPurpose
    /// Whether the room exists yet.
    package let stage: RoomCreationStage
    /// The room's first message, queued once the room exists.
    package let firstMessage: FirstMessage?
    /// Whether a direct chat reads its person's profile before it is created, and ends `M_NOT_FOUND` when the server
    /// says they do not exist (`OpenDMCommand` version 3).
    package let checksInvitee: Bool

    /// A new creation of `request` for `purpose` with a fresh key in its `creation_content`, inviting `thirdParty` by
    /// address; an `invite_3pid` the request names is dropped with its token, never stored or sent.
    package init(
        request: CreateRoomRequest, thirdParty: [ThirdPartyInvitee] = [], purpose: RoomCreationPurpose, firstMessage: FirstMessage? = nil,
        checksInvitee: Bool = false
    ) {
        var generator = SystemRandomNumberGenerator()
        let key = Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }).base64EncodedString()
        var creation = request.creationContent ?? JSONObject()
        creation[RoomCreationSteps.keyMember] = .string(key)
        self.init(
            request: CreateRoomRequest(
                visibility: request.visibility, roomAliasName: request.roomAliasName, name: request.name, topic: request.topic, invite: request.invite,
                invite3pid: nil, roomVersion: request.roomVersion, creationContent: creation, initialState: request.initialState,
                preset: request.preset, isDirect: request.isDirect, powerLevelContentOverride: request.powerLevelContentOverride,
                extensions: request.extensions),
            key: key, thirdParty: thirdParty, purpose: purpose, stage: .requested, firstMessage: firstMessage, checksInvitee: checksInvitee)
    }

    /// A payload from its parts.
    private init(
        request: CreateRoomRequest, key: String, thirdParty: [ThirdPartyInvitee], purpose: RoomCreationPurpose, stage: RoomCreationStage,
        firstMessage: FirstMessage?, checksInvitee: Bool
    ) {
        self.checksInvitee = checksInvitee
        self.request = request
        self.key = key
        self.thirdParty = thirdParty
        self.purpose = purpose
        self.stage = stage
        self.firstMessage = firstMessage
    }

    /// Decodes the JSON form; a stored request that names `invite_3pid` (an earlier build's) loses it.
    package init(json: JSONView) throws(JSONDecodingError) {
        let stored = try json.decode(CreateRoomRequest.self, at: "request")
        request = CreateRoomRequest(
            visibility: stored.visibility, roomAliasName: stored.roomAliasName, name: stored.name, topic: stored.topic, invite: stored.invite,
            invite3pid: nil, roomVersion: stored.roomVersion, creationContent: stored.creationContent, initialState: stored.initialState,
            preset: stored.preset, isDirect: stored.isDirect, powerLevelContentOverride: stored.powerLevelContentOverride, extensions: stored.extensions)
        key = try json.decode(String.self, at: "key")
        thirdParty = try json.decodeOptional([ThirdPartyInvitee].self, at: "thirdParty") ?? []
        purpose = try json.decode(RoomCreationPurpose.self, at: "purpose")
        stage = try SendText.nullable(RoomId.self, at: "room", of: json).map(RoomCreationStage.created) ?? .requested
        firstMessage = try json["message"].map { message throws(JSONDecodingError) in try FirstMessage(json: message) }
        checksInvitee = try json.decodeOptional(Bool.self, at: "checksInvitee") ?? false
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        let room: JSONValue =
            switch stage {
            case .requested: .null
            case .created(let room): room.jsonValue()
            }
        var object: JSONObject = ["request": request.jsonValue(), "key": .string(key)]
        if !thirdParty.isEmpty {
            object["thirdParty"] = .array(thirdParty.map { $0.jsonValue() })
        }
        object["purpose"] = purpose.jsonValue()
        if let firstMessage {
            object["message"] = firstMessage.jsonValue()
        }
        if checksInvitee {
            object["checksInvitee"] = true
        }
        object["room"] = room
        return .object(object)
    }

    /// The same creation, answered with `room`.
    func created(_ room: RoomId) -> RoomCreationPayload {
        RoomCreationPayload(
            request: request, key: key, thirdParty: thirdParty, purpose: purpose, stage: .created(room), firstMessage: firstMessage,
            checksInvitee: checksInvitee)
    }
}

/// Reads the room a creation produced (DC 9.5: "create the DM, then send" waits for the intent's handle, then
/// names the room).
package enum RoomCreations {
    /// The room of the creation intent `intent`: known once created, unknown while it is still running.
    package static func room(of intent: IntentID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Knowledge<RoomId> {
        let payload: IntentPayloadLookup<RoomCreationPayload>
        switch try IntentRecords.payload(of: intent, as: CreateRoomKind.self, in: snapshot) {
        case .otherKind: payload = try IntentRecords.payload(of: intent, as: OpenDMKind.self, in: snapshot)
        case let other: payload = other
        }
        guard case .found(let found) = payload else {
            return .confirmedAbsent
        }
        switch found.stage {
        case .created(let room): return .known(room)
        case .requested: return .unknown(.notYetLoaded)
        }
    }
}
