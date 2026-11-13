package import FabricCore
import FabricJSON

/// One account of the server model: a user's device and the token that acts as it.
package struct ModelAccount: Sendable, Equatable {
    /// The user.
    package let userId: UserId
    /// The device.
    package let deviceId: DeviceId
    /// The device's access token.
    package let accessToken: AccessToken
    /// Whether the user is a guest.
    package let kind: ModelAccountKind
}

/// Whether an account's user is a full user or a guest (`POST /register?kind=guest`).
package enum ModelAccountKind: Sendable, Hashable {
    /// A full user.
    case full
    /// A guest.
    case guest
}

/// A user of the model.
struct UserRecord {
    /// The user ID text.
    let id: String
    /// Full user or guest; an upgrade in place turns a guest into a full user.
    var kind: ModelAccountKind
}

/// The token of a device: its text, which only the model and its answers hold, and the value callers present.
struct TokenRecord {
    /// The text sent in answers.
    let text: String
    /// The value compared with a caller's token.
    let token: AccessToken
}

/// A one-time or fallback key a device uploaded, under its key ID (`signed_curve25519:AAAAAQ`).
struct UploadedKey {
    /// The key ID, `<algorithm>:<id>`.
    let id: String
    /// The key object as uploaded.
    let value: JSONValue

    /// The algorithm part of the key ID.
    var algorithm: String {
        String(id.prefix { $0 != ":" })
    }
}

/// A device's fallback key and whether a claim handed it out.
struct FallbackRecord {
    /// The key.
    let key: UploadedKey
    /// Whether a claim returned it since it was uploaded.
    var used: Bool
}

/// A to-device message waiting for its recipient's next `/sync`.
struct QueuedToDevice {
    /// The stream position it was queued at.
    let position: Int
    /// The sending user.
    let sender: String
    /// The event type.
    let type: String
    /// The content.
    let content: JSONValue
}

/// A device of the model.
struct DeviceRecord {
    /// The owning user's ID text.
    let user: String
    /// The device ID text.
    let device: String
    /// The live token.
    var token: TokenRecord
    /// The uploaded device keys, as uploaded.
    var deviceKeys: JSONValue?
    /// Unclaimed one-time keys, in key-ID order: claims take the first (tuwunel's order).
    var oneTimeKeys: [UploadedKey] = []
    /// The fallback key.
    var fallback: FallbackRecord?
    /// To-device messages not yet acknowledged by a `/sync` from a later position.
    var toDevice: [QueuedToDevice] = []

    /// How many one-time keys of each algorithm remain, `signed_curve25519` always listed.
    var oneTimeKeyCounts: JSONValue {
        var counts: [String: Int] = ["signed_curve25519": 0]
        for key in oneTimeKeys {
            counts[key.algorithm, default: 0] &+= 1
        }
        return .members(counts.keys.sorted().map { ModelMember($0, .int(counts[$0] ?? 0)) })
    }

    /// The algorithms of an unused fallback key.
    var unusedFallbackTypes: JSONValue {
        guard let fallback, !fallback.used else {
            return []
        }
        return [.string(fallback.key.algorithm)]
    }
}

/// Where a device is in the model.
struct DeviceRef: Hashable {
    /// The user ID text.
    let user: String
    /// The device ID text.
    let device: String
}

/// The transaction of an event a client sent with `PUT /send/{txnId}`.
struct EventTransaction: Hashable {
    /// The sending device.
    let device: DeviceRef
    /// The transaction ID.
    let id: String
}

/// One event of a room's timeline.
struct EventRecord {
    /// The event ID.
    let eventId: String
    /// The stream position.
    let position: Int
    /// The sender's user ID text.
    let sender: String
    /// The event type.
    let type: String
    /// The state key of a state event.
    let stateKey: String?
    /// The content: as sent, or what the room version's redaction algorithm keeps of it once a redaction applied
    /// (`redact(keeping:because:)`).
    private(set) var content: JSONValue
    /// The server's wall clock when it was written.
    let originServerTs: Int64
    /// The client transaction that sent it.
    let transaction: EventTransaction?
    /// The event a redaction redacts, given at the top level as tuwunel gives it to clients beside `content.redacts`;
    /// absent for every other event.
    var redacts: String? = nil
    /// The redaction event that redacted this one, as `unsigned.redacted_because` gives it; absent while the event is
    /// whole. Once set it is all of the event's `unsigned`: tuwunel's redaction replaces the stored `unsigned` with
    /// `{redacted_because}`, dropping the `transaction_id` its send stored there, and the spec's redaction algorithm keeps
    /// no `unsigned` either.
    private(set) var redactedBecause: JSONValue? = nil

    /// Replaces the content with `kept`, what the redaction algorithm keeps of it, and records `redaction` as the
    /// event that redacted it: a later redaction of the same event replaces the record, as tuwunel redacts again.
    mutating func redact(keeping kept: JSONValue, because redaction: JSONValue) {
        content = kept
        redactedBecause = redaction
    }

    /// The event as `/sync` gives it, without `room_id` (the spec's `ClientEventWithoutRoomID`); `transaction_id` goes
    /// to every device of the sender while the event is whole, as tuwunel does, so a sender never matches its local
    /// echo to an event already redacted.
    func clientEvent(for user: String) -> JSONValue {
        clientEvent(for: user, room: nil)
    }

    /// The event as `/members` and `/state` give it, with `room_id` (the spec's `ClientEvent`, which tuwunel follows):
    /// a client reading the room's state outside a `/sync` learns from the event itself which room it belongs to.
    func clientEvent(for user: String, in room: String) -> JSONValue {
        clientEvent(for: user, room: room)
    }

    /// The event's fields, with `room_id` when `room` is given.
    private func clientEvent(for user: String, room: String?) -> JSONValue {
        var members = [
            ModelMember("content", content), ModelMember("event_id", .string(eventId)),
            ModelMember("origin_server_ts", .number(JSONNumber(originServerTs))),
        ]
        if let redacts {
            members.append(ModelMember("redacts", .string(redacts)))
        }
        if let room {
            members.append(ModelMember("room_id", .string(room)))
        }
        members.append(ModelMember("sender", .string(sender)))
        if let stateKey {
            members.append(ModelMember("state_key", .string(stateKey)))
        }
        members.append(ModelMember("type", .string(type)))
        var unsigned: [ModelMember] = []
        if let redactedBecause {
            unsigned.append(ModelMember("redacted_because", redactedBecause))
        } else if let transaction, transaction.device.user == user {
            unsigned.append(ModelMember("transaction_id", .string(transaction.id)))
        }
        if !unsigned.isEmpty {
            members.append(ModelMember("unsigned", .members(unsigned)))
        }
        return .members(members)
    }

    /// The stripped state event of an invite (`invite_state`).
    var stripped: JSONValue {
        .members([
            ModelMember("content", content), ModelMember("sender", .string(sender)),
            ModelMember("state_key", .string(stateKey ?? "")), ModelMember("type", .string(type)),
        ])
    }
}

/// A room's joined and invited member counts, as a `/sync` summary gives them.
struct MemberCounts: Equatable {
    /// Users whose membership is `join`.
    var joined = 0
    /// Users whose membership is `invite`.
    var invited = 0
}

/// The key of a piece of room state.
struct StateKey: Hashable {
    /// The event type.
    let type: String
    /// The state key.
    let key: String
}

/// A room of the model.
struct RoomRecord {
    /// The room ID text.
    let id: String
    /// Every event in order.
    var events: [EventRecord] = []
    /// The current state: the index in `events` of each piece's latest event.
    var state: [StateKey: Int] = [:]

    /// The state after the first `count` events.
    func state(after count: Int) -> [StateKey: Int] {
        var state: [StateKey: Int] = [:]
        for index in 0..<min(count, events.count) {
            if let key = events[index].stateKey {
                state[StateKey(type: events[index].type, key: key)] = index
            }
        }
        return state
    }

    /// `user`'s membership in `state`.
    func membership(of user: String, in state: [StateKey: Int]) -> String? {
        state[StateKey(type: "m.room.member", key: user)].flatMap { events[$0].content.field("membership")?.textValue }
    }

    /// How many users `state` lists as joined and as invited.
    func memberCounts(in state: [StateKey: Int]) -> MemberCounts {
        var counts = MemberCounts()
        for (key, index) in state where key.type == "m.room.member" {
            switch events[index].content.field("membership")?.textValue {
            case "join": counts.joined &+= 1
            case "invite": counts.invited &+= 1
            default: break
            }
        }
        return counts
    }

    /// `user`'s current membership.
    func membership(of user: String) -> String? {
        membership(of: user, in: state)
    }

    /// `user`'s membership once every event up to and including stream position `position` was written.
    func membership(of user: String, atPosition position: Int) -> String? {
        membership(of: user, in: state(after: events.prefix { $0.position <= position }.count))
    }

    /// Whether `user` may read the room's state, as tuwunel decides: a joined user always; anyone else by the room's
    /// history visibility, `world_readable` anyone, `invited` a user invited now, `shared` (also when none is set) a
    /// user who was ever joined, any other nobody. So a former member of a `shared` room reads its current state.
    func maySeeState(_ user: String) -> Bool {
        let membership = membership(of: user)
        guard membership != "join" else {
            return true
        }
        switch content("m.room.history_visibility")?.field("history_visibility")?.textValue ?? "shared" {
        case "world_readable":
            return true
        case "invited":
            return membership == "invite"
        case "shared":
            return events.contains {
                $0.type == "m.room.member" && $0.stateKey == user && $0.content.field("membership")?.textValue == "join"
            }
        default:
            return false
        }
    }

    /// The content of the current state piece `type`/`key`.
    func content(_ type: String, _ key: String = "") -> JSONValue? {
        state[StateKey(type: type, key: key)].map { events[$0].content }
    }

    /// The users whose current membership is `join`.
    var joinedUsers: [String] {
        state.keys.filter { $0.type == "m.room.member" && membership(of: $0.key) == "join" }.map(\.key).sorted()
    }

    /// The state events of `state` in the order they were written.
    func events(of state: [StateKey: Int]) -> [EventRecord] {
        state.values.sorted().map { events[$0] }
    }
}

/// An account-data entry: global when `room` is absent.
struct AccountDataEntry {
    /// The owning user's ID text.
    let user: String
    /// The room, for room account data.
    let room: String?
    /// The type.
    let type: String
    /// The content.
    let content: JSONValue
    /// The stream position it was written at.
    let position: Int
}

/// A leave tuwunel answers without writing a leave event (its `clear_local_leave`): a leave by a user with no
/// membership in the room, of a room the server does not hold, or of a room the user already left or is banned from.
/// It marks the room left for the user at a new stream position, so the next incremental `/sync` lists the room under
/// `rooms.leave` once, as tuwunel does.
struct LocalLeave {
    /// The leaving user's ID text.
    let user: String
    /// The room ID text, of a room the model may not hold.
    let room: String
    /// The leave at the position it marks: `{"membership": "leave"}` by the user about the user. Only the `/sync`
    /// section of a room the model does not hold shows it, in `state`, as tuwunel shows a stand-in leave there; a held
    /// room's section shows the room's own events up to the position, or the room's state when it wrote none.
    let marker: EventRecord
}

/// A user's published cross-signing keys (`POST /keys/device_signing/upload`), each as uploaded with the signatures
/// `POST /keys/signatures/upload` added since.
struct CrossSigningRecord {
    /// The master key.
    var master: JSONValue?
    /// The self-signing key.
    var selfSigning: JSONValue?
    /// The user-signing key.
    var userSigning: JSONValue?
}

/// A device-list change: `user`'s device keys changed at `position`.
struct DeviceListChange {
    /// The user ID text.
    let user: String
    /// The stream position.
    let position: Int
}

/// The mutable state of the server model, behind `ServerModel`'s lock.
struct ModelState {
    /// The server name of every ID the model makes.
    let serverName: String
    /// The token `m.login.registration_token` stages must present.
    let registrationToken: String
    /// Whether guests may register.
    let guestRegistration: GuestRegistration
    /// Events of a room the first `/sync` that shows it gives at most.
    let timelineLimit: Int
    /// The last stream position handed out.
    var position = 0
    /// Users by ID text.
    var users: [String: UserRecord] = [:]
    /// Devices in creation order.
    var devices: [DeviceRecord] = []
    /// Tokens no longer valid, by text.
    var revokedTokens: Set<String> = []
    /// The devices deleted (`POST /delete_devices`, `DELETE /devices/{deviceId}`): no longer listed by `GET /devices`,
    /// their tokens refused.
    var deletedDevices: Set<DeviceRef> = []
    /// Request-sender callers and the device each acts as.
    var bindings: [AccountKey: DeviceRef] = [:]
    /// Rooms by ID text.
    var rooms: [String: RoomRecord] = [:]
    /// Room IDs in creation order.
    var roomOrder: [String] = []
    /// Event IDs of sent transactions.
    var sentTransactions: [EventTransaction: String] = [:]
    /// To-device transactions already delivered.
    var toDeviceTransactions: Set<EventTransaction> = []
    /// Account data in write order.
    var accountData: [AccountDataEntry] = []
    /// Each user's latest receipt of each type in each room, in write order.
    var receipts: [ReceiptRecord] = []
    /// Device-list changes in order.
    var deviceListChanges: [DeviceListChange] = []
    /// Each user's published cross-signing keys, by user ID text.
    var crossSigning: [String: CrossSigningRecord] = [:]
    /// Leaves that wrote no leave event, in order.
    var localLeaves: [LocalLeave] = []
    /// Open user-interactive authentication sessions by ID.
    var uiaSessions: Set<String> = []
    /// What guests may call.
    var guestGate = GuestGate.open
    /// Guest requests the strict gate refused.
    var guestForbidden = 0
    /// How a guest upgrade is answered.
    var upgrade = GuestUpgrade.asTuwunel
    /// An upgrade answer held back (`OldGuestToken.revokedBeforeAnswer`, `.keptAnswerHeld`).
    var heldUpgrade: HeldAnswer?
    /// Devices whose `/sync`s the test holds back (`ServerModel.holdSyncs(of:)`): each parks unanswered until released.
    var heldSyncs: Set<DeviceRef> = []
    /// Who is typing in each room, by room ID text (`TypingRoutes.swift`).
    var typing: [String: RoomTyping] = [:]
    /// Counters for IDs.
    private var counters = IdentifierCounters()

    /// A state for a server called `serverName`.
    init(serverName: String, registrationToken: String, guestRegistration: GuestRegistration, timelineLimit: Int) {
        self.serverName = serverName
        self.registrationToken = registrationToken
        self.guestRegistration = guestRegistration
        self.timelineLimit = timelineLimit
    }

    /// Clears what a fork does not take from its parent (`ServerModel.fork(onto:)`): a held upgrade answer, which answers
    /// a request the parent's server holds, and the guest gate's refusal count, which counts the fork's own requests from
    /// 0 as `InProcessPeer.fork(over:)` counts from 0.
    mutating func forkReset() {
        heldUpgrade = nil
        guestForbidden = 0
    }

    // MARK: Positions and identifiers

    /// The next stream position.
    mutating func nextPosition() -> Int {
        position &+= 1
        return position
    }

    /// A new room ID for a room of `version`: opaque from version 12 on, as tuwunel makes them from the create event's
    /// hash, and `!<opaque>:<server>` before it, as tuwunel's `RoomId::new_v1` makes them.
    mutating func newRoomId(version: ModelRoomVersion) -> String {
        let opaque = "!mroom\(counters.next(.room))"
        return version.roomIdsNameTheServer ? "\(opaque):\(serverName)" : opaque
    }

    /// A new event ID.
    mutating func newEventId() -> String {
        "$mev\(counters.next(.event))"
    }

    /// A new device ID.
    mutating func newDeviceId() -> String {
        "MDEV\(counters.next(.device))"
    }

    /// A new token text.
    mutating func newTokenText() -> TokenRecord {
        let text = "mtok_\(counters.next(.token))"
        return TokenRecord(text: text, token: AccessToken(text))
    }

    /// A new UIA session ID.
    mutating func newSession() -> String {
        let session = "msession\(counters.next(.session))"
        uiaSessions.insert(session)
        return session
    }

    /// A new guest localpart, digits only as guests get from servers.
    mutating func newGuestLocalpart() -> String {
        "\(counters.next(.guest))"
    }

    // MARK: Accounts

    /// Registers `localpart` as a user of `kind` with a first device; refused when the user exists.
    mutating func register(localpart: String, kind: ModelAccountKind, deviceId: String?) throws(ModelRefusal)
        -> DeviceRef
    {
        let user = "@\(localpart):\(serverName)"
        guard users[user] == nil, (try? UserId(strict: user)) != nil else {
            throw .userInUse
        }
        users[user] = UserRecord(id: user, kind: kind)
        return addDevice(user: user, deviceId: deviceId)
    }

    /// A new device of `user` with a fresh token; a `deviceId` the user already has gets a new token instead.
    mutating func addDevice(user: String, deviceId: String?) -> DeviceRef {
        let token = newTokenText()
        if let deviceId, let index = devices.firstIndex(where: { $0.user == user && $0.device == deviceId }) {
            revokedTokens.insert(devices[index].token.text)
            devices[index].token = token
            return DeviceRef(user: user, device: deviceId)
        }
        let device = deviceId ?? newDeviceId()
        devices.append(DeviceRecord(user: user, device: device, token: token))
        return DeviceRef(user: user, device: device)
    }

    /// The index of `reference`'s device.
    func deviceIndex(_ reference: DeviceRef) -> Int? {
        devices.firstIndex { $0.user == reference.user && $0.device == reference.device }
    }

    /// The account of `reference`'s device.
    func account(_ reference: DeviceRef) -> ModelAccount? {
        guard let index = deviceIndex(reference), let user = users[reference.user],
            let userId = try? UserId(reference.user), let deviceId = try? DeviceId(reference.device)
        else {
            return nil
        }
        return ModelAccount(userId: userId, deviceId: deviceId, accessToken: devices[index].token.token, kind: user.kind)
    }

    /// The device a caller acts as: its bound account, or the live device of its bearer token.
    func device(of caller: ServerCaller) throws(ModelRefusal) -> DeviceRef {
        switch caller {
        case .anonymous:
            throw .missingToken
        case .account(let key):
            guard let bound = bindings[key], deviceIndex(bound) != nil else {
                throw .unknownToken
            }
            return bound
        case .bearer(let token):
            guard let device = devices.first(where: { $0.token.token == token }) else {
                throw .unknownToken
            }
            return DeviceRef(user: device.user, device: device.device)
        }
    }

    /// Whether `caller` presents a token the model revoked.
    func presentsRevokedToken(_ caller: ServerCaller) -> Bool {
        guard case .bearer(let token) = caller else {
            return false
        }
        return revokedTokens.contains { AccessToken($0) == token }
    }

    /// Deletes `reference`'s device as a server does: `GET /devices` no longer lists it and its token is refused.
    mutating func deleteDevice(_ reference: DeviceRef) {
        guard let index = deviceIndex(reference) else {
            return
        }
        revokedTokens.insert(devices[index].token.text)
        deletedDevices.insert(reference)
    }

    /// The devices of `user` the server lists (`GET /devices`), in creation order: every device not deleted.
    func listedDevices(of user: String) -> [DeviceRecord] {
        devices.filter { $0.user == user && !deletedDevices.contains(DeviceRef(user: $0.user, device: $0.device)) }
    }

    /// Replaces `reference`'s token with a new one, the old one answered 401 from now on.
    mutating func rotateToken(of reference: DeviceRef) -> TokenRecord? {
        guard let index = deviceIndex(reference) else {
            return nil
        }
        revokedTokens.insert(devices[index].token.text)
        let token = newTokenText()
        devices[index].token = token
        return token
    }

    /// The registration answer of `reference`: user, device and token.
    func registrationAnswer(_ reference: DeviceRef) -> ServerResponse {
        let token = deviceIndex(reference).map { devices[$0].token.text } ?? ""
        return .ok(
            .members([
                ModelMember("access_token", .string(token)), ModelMember("device_id", .string(reference.device)),
                ModelMember("user_id", .string(reference.user)),
            ]))
    }

    // MARK: Rooms

    /// Appends an event to `room` at a new position and returns its ID.
    @discardableResult
    mutating func append(
        to room: String, sender: String, type: String, stateKey: String?, content: JSONValue, now: ServerInstant,
        transaction: EventTransaction? = nil, redacts: String? = nil
    ) -> String {
        let eventId = newEventId()
        let event = EventRecord(
            eventId: eventId, position: nextPosition(), sender: sender, type: type, stateKey: stateKey,
            content: content, originServerTs: now.milliseconds, transaction: transaction, redacts: redacts)
        guard var record = rooms[room] else {
            return eventId
        }
        record.events.append(event)
        if let stateKey {
            record.state[StateKey(type: type, key: stateKey)] = record.events.count &- 1
        }
        rooms[room] = record
        if let transaction {
            sentTransactions[transaction] = eventId
        }
        return eventId
    }

    /// The membership content of `user` set to `membership`, with the localpart as display name.
    func memberContent(_ membership: String, of user: String) -> JSONValue {
        let localpart = String(user.dropFirst().prefix { $0 != ":" })
        return .members([ModelMember("displayname", .string(localpart)), ModelMember("membership", .string(membership))])
    }

    /// The stream position at which `user` last left `room`, or `nil` while the user is joined or invited or never
    /// left: the user's own leave or ban event, or a later leave that wrote none (`LocalLeave`), as tuwunel keeps one
    /// left position per user and room that a join or an invite clears.
    func leftPosition(of user: String, in room: String) -> Int? {
        let local = localLeaves.last { $0.user == user && $0.room == room }?.marker.position
        guard let record = rooms[room], let index = record.state[StateKey(type: "m.room.member", key: user)] else {
            return local
        }
        let membership = record.events[index]
        switch membership.content.field("membership")?.textValue {
        case "leave", "ban":
            return max(membership.position, local ?? membership.position)
        default:
            return nil
        }
    }

    /// Whether `user` shares a room with `other` where both are joined, or is `other`.
    func sharesRoom(_ user: String, with other: String) -> Bool {
        user == other
            || rooms.values.contains { $0.membership(of: user) == "join" && $0.membership(of: other) == "join" }
    }
}

/// Which counter an identifier comes from.
private enum IdentifierKind: CaseIterable {
    /// Rooms.
    case room
    /// Events.
    case event
    /// Devices.
    case device
    /// Tokens.
    case token
    /// UIA sessions.
    case session
    /// Guest localparts.
    case guest
}

/// Per-kind counters: every identifier the model makes is deterministic.
private struct IdentifierCounters {
    /// The last number handed out per kind.
    private var values: [IdentifierKind: Int] = [:]

    /// The next number of `kind`, from 1.
    mutating func next(_ kind: IdentifierKind) -> Int {
        let value = values[kind, default: 0] &+ 1
        values[kind] = value
        return value
    }
}

/// Whether the model registers guests.
package enum GuestRegistration: Sendable, Hashable {
    /// `POST /register?kind=guest` makes a guest (tuwunel's `allow_guest_registration = true`).
    case allowed
    /// It is refused with 403 `M_GUEST_ACCESS_FORBIDDEN`, as tuwunel refuses it by default.
    case disabled
}

/// An answer the model holds back until the test releases it.
struct HeldAnswer {
    /// The parked request it answers.
    let request: ServerRequest
    /// The answer.
    let response: ServerResponse
}
