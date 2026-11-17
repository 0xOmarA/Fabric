package import FabricCore
package import FabricJSON

/// The rooms, spaces and directory side of the capability server (PLAN W15.2): the set-up a rooms capability test
/// starts from, made straight at tuwunel as the counterpart who owns it (a public room under an address, a room people
/// knock on, a space with a room in it), and the reads that observe what the composed app did, where another user
/// sees it: a room's state and memberships as tuwunel serves them to a member, the room directory, a space's hierarchy,
/// a user's account data, and what a counterpart's nio received in its own sync.
///
/// ```swift
/// let room = try await server.createRoom(as: bob.account, CapabilityRoomSetup(name: "Plans", joinRule: .publicRoom))
/// let state = try await server.state(of: room, as: bob.account)
/// let name = state.first { $0.type == "m.room.name" }?.string("name")
/// ```
extension CapabilityServer {
    /// A name of this test's own, unique on the shared server: `base` followed by the tenant's tag. Aliases and
    /// directory entries are global, so a test names them with this and asserts on its own entries only.
    package func ownName(_ base: String) -> String {
        tenant.name(base)
    }

    /// The server's name, which addresses (`#local:server`) end with.
    package var serverName: String {
        tenant.serverName
    }

    /// Creates the room `setup` describes as `owner` straight at tuwunel (a set-up step, not the capability under test),
    /// and joins each of `setup.members` to it.
    package func createRoom(as owner: TestAccount, _ setup: CapabilityRoomSetup) async throws(HarnessFailure) -> RoomId {
        let path = "/_matrix/client/v3/createRoom"
        let response = try await tenant.request(RawAdminRequest(method: .post, path: path, body: setup.body), as: owner)
            .requiring(status: 200..<300, path: path)
        let root = try response.document().root
        let room = try Self.decoded("the createRoom answer") { () throws(JSONDecodingError) in
            try root.decode(RoomId.self, at: "room_id")
        }
        for member in setup.members {
            try await join(member, to: room)
        }
        return room
    }

    /// Sends the state event `type` with `stateKey` and `content` into `room` as `sender` straight at tuwunel; its event.
    @discardableResult
    package func setState(
        _ type: String, stateKey: String = "", content: JSONValue, in room: RoomId, as sender: TestAccount
    ) async throws(HarnessFailure) -> EventId {
        let path = "/_matrix/client/v3/rooms/\(Self.escaped(room.rawValue))/state/\(Self.escaped(type))/\(Self.escaped(stateKey))"
        let response = try await tenant.request(RawAdminRequest(method: .put, path: path, body: content), as: sender)
            .requiring(status: 200..<300, path: path)
        let root = try response.document().root
        return try Self.decoded("the state event's answer") { () throws(JSONDecodingError) in
            try root.decode(EventId.self, at: "event_id")
        }
    }

    /// Lists `child` in `space` as `sender` (`m.space.child` naming the server as the way in), straight at tuwunel.
    @discardableResult
    package func addChild(_ child: RoomId, to space: RoomId, as sender: TestAccount) async throws(HarnessFailure) -> EventId {
        try await setState("m.space.child", stateKey: child.rawValue, content: ["via": .array([.string(serverName)])], in: space, as: sender)
    }

    /// Invites `user` to `room` as `inviter` straight at tuwunel.
    package func invite(_ user: UserId, to room: RoomId, as inviter: TestAccount) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/rooms/\(Self.escaped(room.rawValue))/invite"
        _ = try await tenant.request(RawAdminRequest(method: .post, path: path, body: ["user_id": .string(user.rawValue)]), as: inviter)
            .requiring(status: 200..<300, path: path)
    }

    /// Asks to join `room` as `account` with `reason` straight at tuwunel (`POST /knock/{roomIdOrAlias}`).
    package func knock(_ account: TestAccount, on room: RoomId, reason: String) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/knock/\(Self.escaped(room.rawValue))"
        _ = try await tenant.request(RawAdminRequest(method: .post, path: path, body: ["reason": .string(reason)]), as: account)
            .requiring(status: 200..<300, path: path)
    }

    /// The current state of `room` as tuwunel serves it to `reader`, a member (`GET /rooms/{roomId}/state`).
    package func state(of room: RoomId, as reader: TestAccount) async throws(HarnessFailure) -> [CapabilityStateEvent] {
        let path = "/_matrix/client/v3/rooms/\(Self.escaped(room.rawValue))/state"
        let response = try await tenant.request(RawAdminRequest(method: .get, path: path), as: reader).requiring(status: 200..<300, path: path)
        let root = try response.document().root
        let events = try Self.decoded("the room's state") { () throws(JSONDecodingError) in
            try root.elements()
        }
        var state: [CapabilityStateEvent] = []
        for event in events {
            state.append(try CapabilityStateEvent(json: event))
        }
        return state
    }

    /// The membership of `user` in `room` as tuwunel serves the room's state to `reader`; nil when the state holds none.
    package func membership(of user: UserId, in room: RoomId, as reader: TestAccount) async throws(HarnessFailure) -> CapabilityStateEvent? {
        try await state(of: room, as: reader).first { $0.type == "m.room.member" && $0.stateKey == user.rawValue }
    }

    /// The rooms tuwunel lists `reader` as joined to (`GET /joined_rooms`).
    package func joinedRooms(of reader: TestAccount) async throws(HarnessFailure) -> [RoomId] {
        let path = "/_matrix/client/v3/joined_rooms"
        let response = try await tenant.request(RawAdminRequest(method: .get, path: path), as: reader).requiring(status: 200..<300, path: path)
        let root = try response.document().root
        return try Self.decoded("the joined rooms") { () throws(JSONDecodingError) in
            try root.decode([RoomId].self, at: "joined_rooms")
        }
    }

    /// The direct chats `owner`'s `m.direct` account data lists at tuwunel, by the other person's user ID; empty when it
    /// has none.
    package func directChats(of owner: TestAccount) async throws(HarnessFailure) -> [String: [RoomId]] {
        let path = "/_matrix/client/v3/user/\(Self.escaped(owner.userID.rawValue))/account_data/m.direct"
        let response = try await tenant.request(RawAdminRequest(method: .get, path: path), as: owner)
        if response.status == 404 {
            return [:]
        }
        let root = try response.requiring(status: 200..<300, path: path).document().root
        return try Self.decoded("m.direct") { () throws(JSONDecodingError) in
            var chats: [String: [RoomId]] = [:]
            for member in try root.members() {
                chats[member.key.rawValue] = try member.value.decode([RoomId].self)
            }
            return chats
        }
    }

    /// The entries of the server's room directory that match `term`, as tuwunel lists them to `reader`
    /// (`POST /publicRooms` with a `generic_search_term`).
    package func publicRooms(matching term: String, as reader: TestAccount) async throws(HarnessFailure) -> [CapabilityPublicRoom] {
        let path = "/_matrix/client/v3/publicRooms"
        let body: JSONValue = ["limit": 50, "filter": ["generic_search_term": .string(term)]]
        let response = try await tenant.request(RawAdminRequest(method: .post, path: path, body: body), as: reader)
            .requiring(status: 200..<300, path: path)
        let root = try response.document().root
        let chunk = try Self.decoded("the directory's page") { () throws(JSONDecodingError) in
            try root.member("chunk").elements()
        }
        var rooms: [CapabilityPublicRoom] = []
        for entry in chunk {
            rooms.append(
                try Self.decoded("a directory entry") { () throws(JSONDecodingError) in
                    CapabilityPublicRoom(
                        room: try entry.decode(RoomId.self, at: "room_id"), name: try entry.decodeIfPresent(String.self, at: "name"),
                        topic: try entry.decodeIfPresent(String.self, at: "topic"), alias: try entry.decodeIfPresent(String.self, at: "canonical_alias"),
                        members: try entry.decode(Int.self, at: "num_joined_members"), joinRule: try entry.decodeIfPresent(String.self, at: "join_rule"))
                })
        }
        return rooms
    }

    /// The rooms `space`'s hierarchy lists below it as tuwunel serves it to `reader` (`GET /rooms/{roomId}/hierarchy`,
    /// one level), the space itself left out.
    package func children(of space: RoomId, as reader: TestAccount) async throws(HarnessFailure) -> [RoomId] {
        let path = "/_matrix/client/v1/rooms/\(Self.escaped(space.rawValue))/hierarchy"
        let response = try await tenant.request(RawAdminRequest(method: .get, path: path, query: ["max_depth": "1"]), as: reader)
            .requiring(status: 200..<300, path: path)
        let root = try response.document().root
        let rooms = try Self.decoded("the space's hierarchy") { () throws(JSONDecodingError) in
            var rooms: [RoomId] = []
            for room in try root.member("rooms").elements() {
                rooms.append(try room.decode(RoomId.self, at: "room_id"))
            }
            return rooms
        }
        return rooms.filter { $0 != space }
    }

    /// Resolves `alias` at tuwunel (`GET /directory/room/{roomAlias}`); nil when the server knows no such address.
    package func resolve(alias: String, as reader: TestAccount) async throws(HarnessFailure) -> RoomId? {
        let path = "/_matrix/client/v3/directory/room/\(Self.escaped(alias))"
        let response = try await tenant.request(RawAdminRequest(method: .get, path: path), as: reader)
        if response.status == 404 {
            return nil
        }
        let root = try response.requiring(status: 200..<300, path: path).document().root
        return try Self.decoded("the resolved address") { () throws(JSONDecodingError) in
            try root.decode(RoomId.self, at: "room_id")
        }
    }
}

/// What a room a counterpart owns starts as (`CapabilityServer.createRoom(as:_:)`): the `createRoom` request's fields
/// a rooms capability test needs.
package struct CapabilityRoomSetup: Sendable, Equatable {
    /// The name.
    package var name: String
    /// The topic, when it has one.
    package var topic: String?
    /// The local part of its address, when it has one.
    package var aliasLocalPart: String?
    /// Whether it is listed in the server's room directory (`visibility: public`).
    package var listed: Bool
    /// Who may join.
    package var joinRule: CapabilityJoinRule
    /// The people invited at creation.
    package var invite: [UserId]
    /// The people joined to it straight after its creation (each must be invited or the rule must let them in).
    package var members: [TestAccount]
    /// Whether it is a space (`creation_content.type` `m.space`).
    package var isSpace: Bool
    /// Whether the people invited at creation get the creator's power (`trusted_private_chat`), so another member may
    /// change the room's settings too; a public room's preset gives them none.
    package var membersAreAdmins: Bool
    /// Whether the invitations at creation say they open a direct chat (`is_direct`).
    package var isDirect: Bool
    /// Whether it is encrypted from its creation (`m.room.encryption` with Megolm in `initial_state`), so the invitations
    /// it sends show it in their stripped state.
    package var encrypted: Bool

    /// A room named `name` of the given parts; by default unlisted, invite-only and with no one else in it.
    package init(
        name: String, topic: String? = nil, aliasLocalPart: String? = nil, listed: Bool = false, joinRule: CapabilityJoinRule = .invite,
        invite: [UserId] = [], members: [TestAccount] = [], isSpace: Bool = false, membersAreAdmins: Bool = false, isDirect: Bool = false,
        encrypted: Bool = false
    ) {
        self.name = name
        self.topic = topic
        self.aliasLocalPart = aliasLocalPart
        self.listed = listed
        self.joinRule = joinRule
        self.invite = invite
        self.members = members
        self.isSpace = isSpace
        self.membersAreAdmins = membersAreAdmins
        self.isDirect = isDirect
        self.encrypted = encrypted
    }

    /// The `createRoom` body: the preset of the rule (public, private or trusted private chat), the rule itself as initial
    /// state when the preset has another, and the members invited first so they can join.
    var body: JSONValue {
        let preset = joinRule == .publicRoom ? "public_chat" : membersAreAdmins ? "trusted_private_chat" : "private_chat"
        var body: JSONObject = [
            "name": .string(name),
            "preset": .string(preset),
            "visibility": .string(listed ? "public" : "private"),
            "invite": .array((invite + members.map(\.userID)).map { .string($0.rawValue) }),
        ]
        if let topic {
            body["topic"] = .string(topic)
        }
        if let aliasLocalPart {
            body["room_alias_name"] = .string(aliasLocalPart)
        }
        if isSpace {
            body["creation_content"] = ["type": "m.space"]
        }
        if isDirect {
            body["is_direct"] = .bool(true)
        }
        var initialState: [JSONValue] = []
        if joinRule == .knock {
            initialState.append(["type": "m.room.join_rules", "state_key": "", "content": ["join_rule": "knock"]])
        }
        if encrypted {
            initialState.append(["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]])
        }
        if !initialState.isEmpty {
            body["initial_state"] = .array(initialState)
        }
        return .object(body)
    }
}

/// The join rule a counterpart's room starts with.
package enum CapabilityJoinRule: Sendable, Equatable {
    /// Anyone may join (`public`).
    case publicRoom
    /// Invited people only (`invite`).
    case invite
    /// Anyone may ask to join (`knock`).
    case knock
}

/// One state event of a room as tuwunel serves it, or as a counterpart's nio received it.
package struct CapabilityStateEvent: Sendable, Equatable {
    /// The event; nil for an invite's stripped state, which carries none.
    package let event: EventId?
    /// Its sender.
    package let sender: UserId
    /// Its type.
    package let type: String
    /// Its state key.
    package let stateKey: String
    /// Its content.
    package let content: JSONValue

    /// An event from its parts.
    package init(event: EventId?, sender: UserId, type: String, stateKey: String, content: JSONValue) {
        self.event = event
        self.sender = sender
        self.type = type
        self.stateKey = stateKey
        self.content = content
    }

    /// One state event of a server's answer (or a nio event's `source`).
    init(json: JSONView) throws(HarnessFailure) {
        self = try CapabilityServer.decoded("a state event") { () throws(JSONDecodingError) in
            CapabilityStateEvent(
                event: try json.decode(EventId.self, at: "event_id"), sender: try json.decode(UserId.self, at: "sender"),
                type: try json.decode(String.self, at: "type"), stateKey: try json.decode(String.self, at: "state_key"),
                content: try json.member("content").value())
        }
    }

    /// The content's string member `key`; nil when it has none.
    package func string(_ key: String) -> String? {
        guard case .string(let text)? = member(key) else {
            return nil
        }
        return text
    }

    /// The content's boolean member `key`; nil when it has none.
    package func flag(_ key: String) -> Bool? {
        guard case .bool(let value)? = member(key) else {
            return nil
        }
        return value
    }

    /// The content's string array member `key`; nil when it has none.
    package func strings(_ key: String) -> [String]? {
        guard case .array(let values)? = member(key) else {
            return nil
        }
        return values.compactMap { value in
            if case .string(let text) = value { text } else { nil }
        }
    }

    /// The content's member `key`; nil when it has none.
    func member(_ key: String) -> JSONValue? {
        guard case .object(let object) = content else {
            return nil
        }
        return object.members.last { $0.key.rawValue == key }?.value
    }
}

/// One entry of the server's room directory.
package struct CapabilityPublicRoom: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Its name.
    package let name: String?
    /// Its topic.
    package let topic: String?
    /// Its canonical address.
    package let alias: String?
    /// How many members have joined.
    package let members: Int
    /// Its join rule, when the server says.
    package let joinRule: String?

    /// An entry of its parts.
    package init(room: RoomId, name: String?, topic: String?, alias: String?, members: Int, joinRule: String?) {
        self.room = room
        self.name = name
        self.topic = topic
        self.alias = alias
        self.members = members
        self.joinRule = joinRule
    }
}

extension CapabilityCounterpart {
    /// The state events of `room`'s history as nio reads and decodes it, oldest first: nio syncs once without waiting,
    /// then pages `/messages` back from its new sync position (`room_messages`, up to 100 events), so every event
    /// the server had when the call began is among them (a name, a membership, a knock, a space's child). The counterpart
    /// must be able to read the room's history: a member, or a room whose history it may see.
    package func stateHistory(in room: RoomId) async throws(HarnessFailure) -> [CapabilityStateEvent] {
        try await nio.syncOnce()
        let result = try await nio.peer.send("room_messages", ["room": .string(room.rawValue), "limit": 100])
        let chunk = try CapabilityServer.decoded("nio's room_messages") { () throws(JSONDecodingError) in
            try result.member("events").elements()
        }
        var events: [CapabilityStateEvent] = []
        for event in chunk {
            guard let source = event["source"], source["state_key"] != nil else {
                continue
            }
            events.append(try CapabilityStateEvent(nioSource: source))
        }
        return events.reversed()
    }

    /// The rooms nio's latest sync listed this counterpart as invited to (syncs once without waiting).
    package func invitedRooms() async throws(HarnessFailure) -> [String] {
        try await nio.syncOnce().invited
    }

    /// The rooms nio's latest sync listed this counterpart as joined to (syncs once without waiting).
    package func joinedRooms() async throws(HarnessFailure) -> [String] {
        try await nio.syncOnce().joined
    }

    /// Joins `room` (an ID or an address) through nio, which syncs once afterwards so it knows the room's state.
    package func join(_ room: String) async throws(HarnessFailure) -> RoomId {
        let result = try await nio.peer.send("join", ["room": .string(room)])
        return try CapabilityServer.decoded("nio's join") { () throws(JSONDecodingError) in
            try result.decode(RoomId.self, at: "room_id")
        }
    }

    /// Sends the state event `type` with `stateKey` and `content` into `room` through nio's own client
    /// (`PUT /rooms/{roomId}/state`, nio's raw request): a change another client makes.
    package func setState(_ type: String, stateKey: String = "", content: JSONValue, in room: RoomId) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/rooms/\(CapabilityServer.escaped(room.rawValue))/state/\(CapabilityServer.escaped(type))/\(CapabilityServer.escaped(stateKey))"
        let result = try await nio.peer.send("raw_request", ["method": "PUT", "path": .string(path), "body": content])
        let status = try CapabilityServer.decoded("nio's raw request") { () throws(JSONDecodingError) in
            try result.decode(Int.self, at: "status")
        }
        guard (200..<300).contains(status) else {
            throw .unexpectedStatus(status: status, path: path, body: (try? result.decode(String.self, at: "body")) ?? "")
        }
    }

    /// Invites `user` to `room` through nio.
    package func invite(_ user: UserId, to room: RoomId) async throws(HarnessFailure) {
        try await nio.invite(user, to: room)
    }

    /// Renames `room` to `name` through nio (`m.room.name`).
    package func rename(_ room: RoomId, to name: String) async throws(HarnessFailure) {
        try await setState("m.room.name", content: ["name": .string(name)], in: room)
    }

    /// Sets `room`'s topic to `topic` through nio (`m.room.topic`).
    package func setTopic(_ topic: String, of room: RoomId) async throws(HarnessFailure) {
        try await setState("m.room.topic", content: ["topic": .string(topic)], in: room)
    }

    /// Sets `room`'s join rule to `rule` through nio (`m.room.join_rules`).
    package func setJoinRule(_ rule: CapabilityJoinRule, of room: RoomId) async throws(HarnessFailure) {
        let text =
            switch rule {
            case .publicRoom: "public"
            case .invite: "invite"
            case .knock: "knock"
            }
        try await setState("m.room.join_rules", content: ["join_rule": .string(text)], in: room)
    }

    /// Asks to join `room` through nio's own client (`POST /knock/{roomIdOrAlias}`, nio's raw request with its session),
    /// stating `reason`: a knock another client makes.
    package func knock(on room: RoomId, reason: String) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/knock/\(CapabilityServer.escaped(room.rawValue))"
        try await request(.post, path, body: ["reason": .string(reason)]).requiring(path: path)
    }

    /// Sets who may read `room`'s history to `visibility` (`m.room.history_visibility`: `invited`, `joined`, `shared` or
    /// `world_readable`) through nio.
    package func setHistoryVisibility(_ visibility: String, of room: RoomId) async throws(HarnessFailure) {
        try await setState("m.room.history_visibility", content: ["history_visibility": .string(visibility)], in: room)
    }

    /// Leaves `room` through nio.
    package func leave(_ room: RoomId) async throws(HarnessFailure) {
        try await nio.leave(room)
    }

    /// Removes `user` from `room` through nio, stating `reason`.
    package func remove(_ user: UserId, from room: RoomId, reason: String) async throws(HarnessFailure) {
        try await nio.kick(user, from: room, reason: reason)
    }
}

extension CapabilityStateEvent {
    /// A state event nio decoded, from its `source`.
    init(nioSource source: JSONView) throws(HarnessFailure) {
        self = try CapabilityServer.decoded("a state event nio received") { () throws(JSONDecodingError) in
            CapabilityStateEvent(
                event: try source.decodeIfPresent(EventId.self, at: "event_id"),
                sender: try source.decode(UserId.self, at: "sender"), type: try source.decode(String.self, at: "type"),
                stateKey: try source.decode(String.self, at: "state_key"), content: try source.member("content").value())
        }
    }
}

/// A room's state or history as a capability test reads it: the event of a type and key, every event of a type, a
/// user's memberships in order.
extension [CapabilityStateEvent] {
    /// The last event of `type` with `stateKey` (the room's current one, in a state or a history), nil when none is.
    package func latest(_ type: String, stateKey: String = "") -> CapabilityStateEvent? {
        last { $0.type == type && $0.stateKey == stateKey }
    }

    /// Every event of `type`, in order, with `stateKey` when it is given.
    package func all(_ type: String, stateKey: String? = nil) -> [CapabilityStateEvent] {
        filter { $0.type == type && (stateKey == nil || $0.stateKey == stateKey) }
    }

    /// `user`'s membership event, the last one.
    package func member(_ user: UserId) -> CapabilityStateEvent? {
        latest("m.room.member", stateKey: user.rawValue)
    }

    /// The content's string member `key` of every event, in order.
    package func values(_ key: String) -> [String?] {
        map { $0.string(key) }
    }

    /// `user`'s memberships, in order: what each of their member events says.
    package func memberships(of user: UserId) -> [String?] {
        all("m.room.member", stateKey: user.rawValue).map { $0.string("membership") }
    }
}
