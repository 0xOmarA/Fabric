package import FabricCore
internal import FabricJSON

/// The message capabilities' reads and writes at tuwunel and nio (PLAN W15.2): every event of a room with the parts an
/// edit, a redaction, a reaction, a reply, a thread reply or a pin carries, read where another user sees it (tuwunel's
/// `/messages` as a member, nio's own sync), and the same kinds of event written by a counterpart for the reverse
/// direction.
///
/// ```swift
/// let atTuwunel = try await server.messageEvents(of: room, as: bob.account)
/// let edit = atTuwunel.first { $0.relation?.type == "m.replace" }
/// let reaction = try await bob.react(to: event, with: "👍", in: room)
/// ```
extension CapabilityServer {
    /// Every event of `room` the server serves `reader` (a member), oldest first, paged to the start with `/messages`,
    /// with its relation, replacement, redaction and pinned list.
    package func messageEvents(of room: RoomId, as reader: TestAccount) async throws(HarnessFailure) -> [CapabilityMessageEvent] {
        let path = "/_matrix/client/v3/rooms/\(Self.escaped(room.rawValue))/messages"
        var collected: [CapabilityMessageEvent] = []
        var from: String?
        repeat {
            var query = ["dir": "b", "limit": "100"]
            if let from {
                query["from"] = from
            }
            let response = try await tenant.request(RawAdminRequest(method: .get, path: path, query: query), as: reader)
                .requiring(status: 200..<300, path: path)
            let root = try response.document().root
            let page = try Self.decoded("the /messages page") { () throws(JSONDecodingError) in
                (try root.member("chunk").elements(), try root.decodeIfPresent(String.self, at: "end"))
            }
            for event in page.0 {
                collected.append(try CapabilityMessageEvent(json: event, what: "an event of /messages"))
            }
            from = page.1
        } while from != nil
        return collected.reversed()
    }

    /// The events `room`'s `m.room.pinned_events` state names, in its order, as the server serves it to `reader`; empty
    /// while the room has no such state.
    package func pinnedEvents(of room: RoomId, as reader: TestAccount) async throws(HarnessFailure) -> [EventId] {
        let path = "/_matrix/client/v3/rooms/\(Self.escaped(room.rawValue))/state/m.room.pinned_events/"
        let response = try await tenant.request(RawAdminRequest(method: .get, path: path), as: reader)
        guard response.status != 404 else {
            return []
        }
        let root = try response.requiring(status: 200..<300, path: path).document().root
        return try Self.decoded("the pinned events") { () throws(JSONDecodingError) in
            try root.decode([EventId].self, at: "pinned")
        }
    }

    /// Gives `user` the power `level` in `room` as `account` (a member who may change the power levels), straight at
    /// tuwunel: the room's current `m.room.power_levels` with `users[user]` set, every other key kept.
    package func setPowerLevel(of user: UserId, to level: Int, in room: RoomId, as account: TestAccount) async throws(HarnessFailure) {
        try await editPowerLevels(of: room, as: account, at: "users", key: user.rawValue, to: level)
    }

    /// Sets the power level needed to send events of `type` in `room` to `level` as `account`, straight at tuwunel: the
    /// room's current `m.room.power_levels` with `events[type]` set, every other key kept.
    package func setEventLevel(of type: String, to level: Int, in room: RoomId, as account: TestAccount) async throws(HarnessFailure) {
        try await editPowerLevels(of: room, as: account, at: "events", key: type, to: level)
    }

    /// Sets `section[key]` of `room`'s current `m.room.power_levels` to `level` as `account`, every other key kept.
    private func editPowerLevels(of room: RoomId, as account: TestAccount, at section: JSONKey, key: String, to level: Int) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/rooms/\(Self.escaped(room.rawValue))/state/m.room.power_levels/"
        let current = try await tenant.request(RawAdminRequest(method: .get, path: path), as: account).requiring(status: 200..<300, path: path)
        let root = try current.document().root
        guard case .object(var levels) = try Self.decoded("the power levels", { () throws(JSONDecodingError) in try root.value() }) else {
            throw .malformed(what: "the power levels", reason: "not an object")
        }
        var entries: JSONObject
        if case .object(let known) = levels[section] {
            entries = known
        } else {
            entries = JSONObject()
        }
        entries[JSONKey(key)] = .number(JSONNumber(level))
        levels[section] = .object(entries)
        _ = try await tenant.request(RawAdminRequest(method: .put, path: path, body: .object(levels)), as: account).requiring(status: 200..<300, path: path)
    }

    /// The devices of `user` whose keys tuwunel serves `reader` (`/keys/query`), by ID: a device is listed once it has
    /// uploaded its identity keys, so a counterpart that queries after it can encrypt for it.
    package func devicesWithKeys(of user: UserId, as reader: TestAccount) async throws(HarnessFailure) -> [String] {
        let path = "/_matrix/client/v3/keys/query"
        let body: JSONValue = ["device_keys": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(user.rawValue), value: .array([]))]))]
        let root = try await tenant.request(RawAdminRequest(method: .post, path: path, body: body), as: reader)
            .requiring(status: 200..<300, path: path).document().root
        return try Self.decoded("the device keys") { () throws(JSONDecodingError) in
            try root["device_keys"]?[JSONKey(user.rawValue)]?.members().map(\.key.rawValue) ?? []
        }
    }
}

extension CapabilityCounterpart {
    /// Syncs once without waiting and returns every event of `room` nio has received so far, oldest first, as its sync
    /// delivered them (a message, a reaction, a redaction, a state event alike).
    package func messageEvents(in room: RoomId) async throws(HarnessFailure) -> [CapabilityMessageEvent] {
        try await nio.syncOnce()
        var events: [CapabilityMessageEvent] = []
        for event in nio.peer.events where event.name == "room_message" || event.name == "room_event" {
            let data = event.data
            guard (try? data.decode(String.self, at: "room_id")) == room.rawValue, let source = data["source"],
                (try? source.decode(String.self, at: "event_id")) != nil
            else {
                continue
            }
            events.append(try CapabilityMessageEvent(json: source, what: "nio's \(event.name)"))
        }
        return events
    }

    /// Sends an event of `type` with `content` into `room` through nio's own client (nio's `room_send`, encrypted when
    /// the room is); its event.
    func send(_ type: String, content: JSONValue, to room: RoomId) async throws(HarnessFailure) -> EventId {
        let result = try await nio.peer.send("send_event", ["room": .string(room.rawValue), "type": .string(type), "content": content])
        return try CapabilityServer.decoded("send_event result") { () throws(JSONDecodingError) in
            try result.decode(EventId.self, at: "event_id")
        }
    }

    /// Replaces the text of its own `event` in `room` with `body` (`m.replace`, `event_replacements.md`); the edit's event.
    package func edit(_ event: EventId, to body: String, in room: RoomId) async throws(HarnessFailure) -> EventId {
        let content: JSONValue = [
            "msgtype": "m.text", "body": .string("* \(body)"),
            "m.new_content": ["msgtype": "m.text", "body": .string(body)],
            "m.relates_to": ["rel_type": "m.replace", "event_id": .string(event.rawValue)],
        ]
        return try await send("m.room.message", content: content, to: room)
    }

    /// Sets `room`'s `m.room.pinned_events` to `events` through nio's own client (`PUT /rooms/{roomId}/state`, nio's raw
    /// request with its session): a pin another client makes. The state event's ID.
    package func pin(_ events: [EventId], in room: RoomId) async throws(HarnessFailure) -> EventId {
        let path = "/_matrix/client/v3/rooms/\(CapabilityServer.escaped(room.rawValue))/state/m.room.pinned_events/"
        let answer = try await request(.put, path, body: ["pinned": .array(events.map { .string($0.rawValue) })]).requiring(path: path)
        return try answer.json { root throws(JSONDecodingError) in try root.decode(EventId.self, at: "event_id") }
    }

    /// Reacts to `event` in `room` with `key` (`m.annotation`); the reaction's event.
    package func react(to event: EventId, with key: String, in room: RoomId) async throws(HarnessFailure) -> EventId {
        let content: JSONValue = ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(event.rawValue), "key": .string(key)]]
        return try await send("m.reaction", content: content, to: room)
    }

    /// Answers `event` in `room` with `body` as a rich reply (`m.in_reply_to`); the reply's event.
    package func reply(to event: EventId, with body: String, in room: RoomId) async throws(HarnessFailure) -> EventId {
        let content: JSONValue = [
            "msgtype": "m.text", "body": .string(body), "m.relates_to": ["m.in_reply_to": ["event_id": .string(event.rawValue)]],
        ]
        return try await send("m.room.message", content: content, to: room)
    }

    /// Answers `event` of `sender` in `room` with `body` as a rich reply carrying the legacy fallback older clients send
    /// (`rich_replies.md` before v1.13): `body` after the `> <sender> quoted` lines and a blank line, and an HTML `body`
    /// after an `<mx-reply>` quote of `quoted`, with `m.in_reply_to` naming `event`; encrypted when the room is. The
    /// reply's event.
    package func reply(to event: EventId, of sender: UserId, quoting quoted: String, with body: String, in room: RoomId) async throws(HarnessFailure)
        -> EventId
    {
        let quote = "<mx-reply><blockquote><a href=\"https://matrix.to/#/\(room.rawValue)/\(event.rawValue)\">In reply to</a> "
            + "<a href=\"https://matrix.to/#/\(sender.rawValue)\">\(sender.rawValue)</a><br>\(quoted)</blockquote></mx-reply>"
        let content: JSONValue = [
            "msgtype": "m.text", "body": .string("> <\(sender.rawValue)> \(quoted)\n\n\(body)"), "format": "org.matrix.custom.html",
            "formatted_body": .string(quote + body), "m.relates_to": ["m.in_reply_to": ["event_id": .string(event.rawValue)]],
        ]
        return try await send("m.room.message", content: content, to: room)
    }

    /// Replies in the thread of `root` in `room` with `body`, as a client without thread-aware replies does: the
    /// `m.thread` relation with the fallback `m.in_reply_to` naming `latest`, `is_falling_back` true (`threading.md`);
    /// the reply's event.
    package func replyInThread(of root: EventId, latest: EventId, with body: String, in room: RoomId) async throws(HarnessFailure) -> EventId {
        let content: JSONValue = [
            "msgtype": "m.text", "body": .string(body),
            "m.relates_to": [
                "rel_type": "m.thread", "event_id": .string(root.rawValue), "is_falling_back": true,
                "m.in_reply_to": ["event_id": .string(latest.rawValue)],
            ],
        ]
        return try await send("m.room.message", content: content, to: room)
    }

    /// Replies in the thread of `root` in `room` to the thread's message `target` with `body`, as a thread-aware client
    /// does (`threading.md` "Replies within threads"): the `m.thread` relation with a real `m.in_reply_to` naming `target`,
    /// `is_falling_back` false; the reply's event.
    package func replyInThread(of root: EventId, answering target: EventId, with body: String, in room: RoomId) async throws(HarnessFailure) -> EventId {
        let content: JSONValue = [
            "msgtype": "m.text", "body": .string(body),
            "m.relates_to": [
                "rel_type": "m.thread", "event_id": .string(root.rawValue), "is_falling_back": false,
                "m.in_reply_to": ["event_id": .string(target.rawValue)],
            ],
        ]
        return try await send("m.room.message", content: content, to: room)
    }

    /// Publishes a cross-signing identity for this person and signs nio's own device with it, through nio's client (the
    /// EI trust extension, `CapabilityServer.trustExtensions`, which the counterpart must have loaded), with the account's
    /// password for the server's authentication stage: a device cross-signed by its owner, which Fabric's default sharing
    /// policy (`crossSignedOnly`, EI 1.18) shares room keys with.
    package func crossSignOwnDevice() async throws(HarnessFailure) {
        try await nio.syncOnce()
        _ = try await nio.peer.send("ext_ei_xsign_bootstrap", ["password": .string(account.password)])
        _ = try await nio.peer.send("ext_ei_xsign_sign_device", ["device_id": .string(account.deviceID.rawValue)])
    }

    /// Redacts `event` in `room` through nio's own client (nio's `room_redact`); the redaction's event.
    package func redact(_ event: EventId, in room: RoomId) async throws(HarnessFailure) -> EventId {
        let result = try await nio.peer.send("redact", ["room": .string(room.rawValue), "event_id": .string(event.rawValue)])
        return try CapabilityServer.decoded("redact result") { () throws(JSONDecodingError) in
            try result.decode(EventId.self, at: "event_id")
        }
    }
}

/// One room event as tuwunel serves it or a counterpart received it, with the parts the message capabilities compare
/// (relations, replacements, redactions, pins; the calls and media capabilities read `CapabilityRoomEvent`'s content fields).
package struct CapabilityMessageEvent: Sendable, Equatable {
    /// The event.
    package let event: EventId
    /// Its sender.
    package let sender: UserId
    /// Its type.
    package let type: String
    /// Its content's `body`, when it has a string one; nil on a redacted event.
    package let body: String?
    /// Its content's `formatted_body`, when it has a string one.
    package let formattedBody: String?
    /// Its content's `m.relates_to`, when it has one.
    package let relation: CapabilityRelation?
    /// The `body` of its `m.new_content` (an edit's new text).
    package let newBody: String?
    /// The event a redaction redacts (top level, or in the content from room version 11).
    package let redacts: EventId?
    /// Whether the server serves it redacted (`unsigned.redacted_because`).
    package let redacted: Bool
    /// The events an `m.room.pinned_events` names.
    package let pinned: [EventId]?

    /// One event's JSON (`what` names it in a failure).
    init(json: JSONView, what: String) throws(HarnessFailure) {
        self = try CapabilityServer.decoded(what) { () throws(JSONDecodingError) in
            let content = json["content"]
            let relates = content?["m.relates_to"]
            let redactsAtTop = try json.decodeIfPresent(EventId.self, at: "redacts")
            let redactsInContent = try content?.decodeIfPresent(EventId.self, at: "redacts")
            return CapabilityMessageEvent(
                event: try json.decode(EventId.self, at: "event_id"), sender: try json.decode(UserId.self, at: "sender"),
                type: try json.decode(String.self, at: "type"), body: try content?.decodeIfPresent(String.self, at: "body"),
                formattedBody: try content?.decodeIfPresent(String.self, at: "formatted_body"),
                relation: try relates.map { relates throws(JSONDecodingError) in try CapabilityRelation(json: relates) },
                newBody: try content?["m.new_content"]?.decodeIfPresent(String.self, at: "body"),
                redacts: redactsAtTop ?? redactsInContent,
                redacted: json["unsigned"]?["redacted_because"] != nil,
                pinned: try content?.decodeIfPresent([EventId].self, at: "pinned"))
        }
    }

    /// An event from its parts.
    private init(
        event: EventId, sender: UserId, type: String, body: String?, formattedBody: String?, relation: CapabilityRelation?, newBody: String?,
        redacts: EventId?, redacted: Bool, pinned: [EventId]?
    ) {
        self.event = event
        self.sender = sender
        self.type = type
        self.body = body
        self.formattedBody = formattedBody
        self.relation = relation
        self.newBody = newBody
        self.redacts = redacts
        self.redacted = redacted
        self.pinned = pinned
    }
}

/// An event's `m.relates_to`.
package struct CapabilityRelation: Sendable, Equatable {
    /// `rel_type`, when it has one (a rich reply alone has none).
    package let type: String?
    /// `event_id`: the event it relates to.
    package let event: EventId?
    /// An annotation's `key`.
    package let key: String?
    /// `m.in_reply_to.event_id`: the event it replies to.
    package let inReplyTo: EventId?
    /// A thread reply's `is_falling_back`, when stated.
    package let isFallingBack: Bool?

    /// A relation from its parts; none is set unless given.
    package init(type: String? = nil, event: EventId? = nil, key: String? = nil, inReplyTo: EventId? = nil, isFallingBack: Bool? = nil) {
        self.type = type
        self.event = event
        self.key = key
        self.inReplyTo = inReplyTo
        self.isFallingBack = isFallingBack
    }

    /// An `m.relates_to` object.
    init(json: JSONView) throws(JSONDecodingError) {
        self.init(
            type: try json.decodeIfPresent(String.self, at: "rel_type"), event: try json.decodeIfPresent(EventId.self, at: "event_id"),
            key: try json.decodeIfPresent(String.self, at: "key"), inReplyTo: try json["m.in_reply_to"]?.decodeIfPresent(EventId.self, at: "event_id"),
            isFallingBack: try json.decodeIfPresent(Bool.self, at: "is_falling_back"))
    }
}

/// The events of a room a capability test compares, narrowed to what one user sent.
extension [CapabilityMessageEvent] {
    /// The `m.room.message` events `user` sent, in order: their messages, edits, replies and thread replies, without their
    /// membership or other state.
    package func messages(from user: UserId) -> [CapabilityMessageEvent] {
        filter { $0.sender == user && $0.type == "m.room.message" }
    }
}
