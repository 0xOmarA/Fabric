package import FabricCore
internal import FabricJSON

/// The live signals of a capability test (PLAN W15.2: typing, presence, read receipts, notifications and mentions), on
/// both sides of the composed app: what a counterpart sends and sees through nio's own handling
/// (`Tests/Peers/capability/ext_capability_signals.py`), and what tuwunel serves a member straight, never through an
/// app's listener.
///
/// The reads answer what each side holds now: nio syncs once without waiting and tuwunel answers an initial `/sync`
/// with `timeout=0`, so a test reads them after the app came to rest and never waits for a signal to arrive.
///
/// ```swift
/// try await bob.setTyping(true, in: room)
/// let seen = try await bob.signals(in: room)            // nio: typing, receipts, presence
/// let served = try await server.served(room, as: bob.account)   // tuwunel: typing, receipts, unread counts
/// ```
extension CapabilityCounterpart {
    /// Starts (`typing`) or stops typing in `room`, as nio's `room_typing` sends it.
    package func setTyping(_ typing: Bool, in room: RoomId) async throws(HarnessFailure) {
        _ = try await nio.peer.send("ext_capability_typing", ["room": .string(room.rawValue), "typing": .bool(typing)])
    }

    /// Sets the counterpart's presence (`online`, `unavailable`, `offline`), as nio's `set_presence` sends it; nio's
    /// later syncs keep it.
    package func setPresence(_ presence: String) async throws(HarnessFailure) {
        _ = try await nio.peer.send("ext_capability_presence", ["presence": .string(presence)])
    }

    /// Sends an unthreaded public read receipt (`m.read`) for `event` in `room`.
    package func markRead(_ event: EventId, in room: RoomId) async throws(HarnessFailure) {
        _ = try await nio.peer.send("ext_capability_read", ["room": .string(room.rawValue), "event_id": .string(event.rawValue)])
    }

    /// Sends a text message into `room` that mentions `user` as a client following the spec does: an HTML pill linking
    /// to the user (`matrix.to`), the plain `body` with their name, and `m.mentions` naming them; its event.
    package func sendMention(of user: UserId, named name: String, saying text: String, to room: RoomId) async throws(HarnessFailure) -> EventId {
        let link = "https://matrix.to/#/\(user.rawValue)"
        let content: JSONValue = [
            "msgtype": "m.text", "body": .string("\(name) \(text)"), "format": "org.matrix.custom.html",
            "formatted_body": .string("<a href=\"\(link)\">\(name)</a> \(text)"), "m.mentions": ["user_ids": [.string(user.rawValue)]],
        ]
        let result = try await nio.peer.send("send_event", ["room": .string(room.rawValue), "type": "m.room.message", "content": content])
        return try CapabilityServer.decoded("send_event result") { () throws(JSONDecodingError) in
            try result.decode(EventId.self, at: "event_id")
        }
    }

    /// `sendMention(of:named:saying:to:)` as a reply in the thread of `root` (`m.thread`, the fallback `m.in_reply_to` naming
    /// `root`, `is_falling_back` true, `threading.md`); its event.
    package func sendMention(of user: UserId, named name: String, saying text: String, inThreadOf root: EventId, to room: RoomId)
        async throws(HarnessFailure) -> EventId
    {
        let link = "https://matrix.to/#/\(user.rawValue)"
        let content: JSONValue = [
            "msgtype": "m.text", "body": .string("\(name) \(text)"), "format": "org.matrix.custom.html",
            "formatted_body": .string("<a href=\"\(link)\">\(name)</a> \(text)"), "m.mentions": ["user_ids": [.string(user.rawValue)]],
            "m.relates_to": [
                "rel_type": "m.thread", "event_id": .string(root.rawValue), "is_falling_back": true,
                "m.in_reply_to": ["event_id": .string(root.rawValue)],
            ],
        ]
        let result = try await nio.peer.send("send_event", ["room": .string(room.rawValue), "type": "m.room.message", "content": content])
        return try CapabilityServer.decoded("send_event result") { () throws(JSONDecodingError) in
            try result.decode(EventId.self, at: "event_id")
        }
    }

    /// Syncs once without waiting and returns what nio holds of `room`'s live signals now.
    package func signals(in room: RoomId) async throws(HarnessFailure) -> CounterpartSignals {
        let seen = try await nio.peer.send("ext_capability_seen", ["room": .string(room.rawValue)])
        return try CapabilityServer.decoded("ext_capability_seen result") { () throws(JSONDecodingError) in
            let receipts = try seen.member("receipts").elements().map { receipt throws(JSONDecodingError) in
                CapabilityReceipt(
                    user: try receipt.decode(UserId.self, at: "user"), event: try receipt.decode(EventId.self, at: "event_id"),
                    thread: try receipt.decodeIfPresent(String.self, at: "thread"))
            }
            var presence: [UserId: String] = [:]
            for member in try seen.member("presence").elements() {
                presence[try member.decode(UserId.self, at: "user")] = try member.decode(String.self, at: "presence")
            }
            return CounterpartSignals(typing: try seen.decode([UserId].self, at: "typing"), receipts: receipts, presence: presence)
        }
    }

    /// Every message nio has received in `room` so far, oldest first, with the users its `m.mentions` names: after the
    /// composition's send was acknowledged, syncing once brings it.
    package func mentions(in room: RoomId) async throws(HarnessFailure) -> [CapabilityMention] {
        try await nio.syncOnce()
        var received: [CapabilityMention] = []
        for event in nio.peer.events(named: "room_message") {
            let data = event.data
            guard (try? data.decode(String.self, at: "room_id")) == room.rawValue else {
                continue
            }
            received.append(
                try CapabilityServer.decoded("nio's room_message") { () throws(JSONDecodingError) in
                    let content = try data.member("source").member("content")
                    return CapabilityMention(
                        event: try data.decode(EventId.self, at: "event_id"), sender: try data.decode(UserId.self, at: "sender"),
                        body: try content.decodeIfPresent(String.self, at: "body"), mentioned: try CapabilityMention.users(in: content))
                })
        }
        return received
    }
}

extension CapabilityServer {
    /// What tuwunel serves `reader`, a member of `room`, of its live signals now: an initial `/sync` with `timeout=0`,
    /// read for the room's `m.typing` and `m.receipt` and its unread counts.
    package func served(_ room: RoomId, as reader: TestAccount) async throws(HarnessFailure) -> ServedSignals {
        let path = "/_matrix/client/v3/sync"
        let response = try await tenant.request(RawAdminRequest(method: .get, path: path, query: ["timeout": "0"]), as: reader)
            .requiring(status: 200..<300, path: path)
        let root = try response.document().root
        let read = try Self.decoded("the /sync answer") { () throws(JSONDecodingError) -> ServedRead in
            let joined = try root["rooms"]?["join"]?.members().last { $0.key.rawValue == room.rawValue }?.value
            guard let joined else {
                return ServedRead(typing: [], receipts: [], notifications: 0, highlights: 0)
            }
            var typing: [UserId] = []
            var receipts: [(user: String, event: String, thread: String?)] = []
            for event in try joined["ephemeral"]?["events"]?.elements() ?? [] {
                switch try event.decode(String.self, at: "type") {
                case "m.typing":
                    typing = try event.member("content").decode([UserId].self, at: "user_ids")
                case "m.receipt":
                    for target in try event.member("content").members() {
                        for user in try target.value["m.read"]?.members() ?? [] {
                            receipts.append((user.key.rawValue, target.key.rawValue, try user.value.decodeIfPresent(String.self, at: "thread_id")))
                        }
                    }
                default:
                    break
                }
            }
            let unread = joined["unread_notifications"]
            return ServedRead(
                typing: typing, receipts: receipts, notifications: try unread?.decodeIfPresent(Int.self, at: "notification_count") ?? 0,
                highlights: try unread?.decodeIfPresent(Int.self, at: "highlight_count") ?? 0)
        }
        var receipts: [CapabilityReceipt] = []
        for receipt in read.receipts {
            receipts.append(
                CapabilityReceipt(
                    user: try Self.identifier(receipt.user, as: UserId.self), event: try Self.identifier(receipt.event, as: EventId.self),
                    thread: receipt.thread))
        }
        return ServedSignals(typing: read.typing, receipts: receipts, notifications: read.notifications, highlights: read.highlights)
    }

    /// Returns once the server serves `reader` `user` typing in `room`, waiting on `reader`'s own long polls (each
    /// returns as soon as something new is there, at most five seconds), at most `steps` of them. The server records a
    /// typing notice on its own real clock while the app's clock is simulated: a test that moved the app's clock before
    /// the server served the notice saw the app's idle stop clear it first on a loaded Mac.
    package func untilTyping(_ user: UserId, in room: RoomId, as reader: TestAccount, steps: Int = 30) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/sync"
        var since: String?
        for _ in 0..<steps {
            if try await served(room, as: reader).typing.contains(user) {
                return
            }
            var query = ["timeout": since == nil ? "0" : "5000"]
            if let since {
                query["since"] = since
            }
            let root = try await tenant.request(RawAdminRequest(method: .get, path: path, query: query), as: reader)
                .requiring(status: 200..<300, path: path).document().root
            since = try Self.decoded("the sync answer") { () throws(JSONDecodingError) in try root.decode(String.self, at: "next_batch") }
        }
        if try await served(room, as: reader).typing.contains(user) {
            return
        }
        throw .timedOut(what: "\(user.rawValue) typing in \(room.rawValue) as \(reader.userID.rawValue) reads it")
    }

    /// `text`, a map key of an answer that holds an identifier, decoded as its JSON string form is.
    static func identifier<Identifier: JSONDecodable>(_ text: String, as type: Identifier.Type) throws(HarnessFailure) -> Identifier {
        do {
            return try JSONDocument.parse(JSONValue.string(text).encoded()).root.decode(Identifier.self)
        } catch {
            throw .malformed(what: "an identifier key", reason: "\(error)")
        }
    }

    /// The display name tuwunel's profile holds for `user`, as `reader` reads it: the name rooms show for them.
    package func displayName(of user: UserId, as reader: TestAccount) async throws(HarnessFailure) -> String {
        let path = "/_matrix/client/v3/profile/\(Self.escaped(user.rawValue))/displayname"
        let response = try await tenant.request(RawAdminRequest(method: .get, path: path), as: reader).requiring(status: 200..<300, path: path)
        let root = try response.document().root
        return try Self.decoded("the display name answer") { () throws(JSONDecodingError) in
            try root.decode(String.self, at: "displayname")
        }
    }

    /// Lists `room` as `account`'s direct chat with `user` in its `m.direct` account data, straight at tuwunel (a
    /// set-up step, as another client of the account would have done when the chat began).
    package func markDirect(_ room: RoomId, with user: UserId, for account: TestAccount) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/user/\(Self.escaped(account.userID.rawValue))/account_data/m.direct"
        let body: JSONValue = [JSONKey(user.rawValue): [.string(room.rawValue)]]
        _ = try await tenant.request(RawAdminRequest(method: .put, path: path, body: body), as: account).requiring(status: 200..<300, path: path)
    }

    /// The event `account`'s read marker (`m.fully_read`) stands at in `room`, as tuwunel holds the account's room
    /// account data; nil while the account never moved it there.
    package func readMarker(in room: RoomId, of account: TestAccount) async throws(HarnessFailure) -> EventId? {
        let path = "/_matrix/client/v3/user/\(Self.escaped(account.userID.rawValue))/rooms/\(Self.escaped(room.rawValue))/account_data/m.fully_read"
        let response = try await tenant.request(RawAdminRequest(method: .get, path: path), as: account)
        if response.status == 404 {
            return nil
        }
        let root = try response.requiring(status: 200..<300, path: path).document().root
        return try Self.decoded("the read marker answer") { () throws(JSONDecodingError) in
            try root.decode(EventId.self, at: "event_id")
        }
    }

    /// The users the `m.mentions` of `event` in `room` names, as tuwunel serves the event to `reader`.
    package func mentioned(by event: EventId, in room: RoomId, as reader: TestAccount) async throws(HarnessFailure) -> [UserId] {
        let path = "/_matrix/client/v3/rooms/\(Self.escaped(room.rawValue))/event/\(Self.escaped(event.rawValue))"
        let response = try await tenant.request(RawAdminRequest(method: .get, path: path), as: reader).requiring(status: 200..<300, path: path)
        let root = try response.document().root
        return try Self.decoded("the event answer") { () throws(JSONDecodingError) in
            try CapabilityMention.users(in: try root.member("content"))
        }
    }
}

/// What a counterpart's nio holds of one room's live signals.
package struct CounterpartSignals: Sendable, Equatable {
    /// The users of the room's latest `m.typing`.
    package let typing: [UserId]
    /// The read receipts nio applied, unthreaded and threaded.
    package let receipts: [CapabilityReceipt]
    /// The presence nio holds of each member of the room it knows.
    package let presence: [UserId: String]
}

/// What tuwunel serves a member of one room's live signals.
package struct ServedSignals: Sendable, Equatable {
    /// The users of the room's `m.typing`.
    package let typing: [UserId]
    /// The room's public read receipts.
    package let receipts: [CapabilityReceipt]
    /// The member's unread notification count in the room.
    package let notifications: Int
    /// The member's unread highlight count in the room.
    package let highlights: Int
}

/// One public read receipt: who read up to which event, in which thread (none for an unthreaded receipt).
package struct CapabilityReceipt: Sendable, Equatable {
    /// The reader.
    package let user: UserId
    /// The event read.
    package let event: EventId
    /// The thread it was sent for (`main` or a root), none when unthreaded.
    package let thread: String?

    /// A receipt from its parts.
    package init(user: UserId, event: EventId, thread: String?) {
        self.user = user
        self.event = event
        self.thread = thread
    }
}

/// One message as a counterpart received it, with the users its `m.mentions` names.
package struct CapabilityMention: Sendable, Equatable {
    /// The event.
    package let event: EventId
    /// Its sender.
    package let sender: UserId
    /// Its `body`.
    package let body: String?
    /// The users of its `m.mentions`, none when it has no `m.mentions`.
    package let mentioned: [UserId]

    /// The users of `content`'s `m.mentions`.
    static func users(in content: JSONView) throws(JSONDecodingError) -> [UserId] {
        try content["m.mentions"]?.decodeIfPresent([UserId].self, at: "user_ids") ?? []
    }
}

/// One room of an initial `/sync` as read, before its receipts' keys are decoded.
private struct ServedRead {
    /// The users of the room's `m.typing`.
    let typing: [UserId]
    /// Each receipt's reader, event and thread, as the answer's keys hold them.
    let receipts: [(user: String, event: String, thread: String?)]
    /// The unread notification count.
    let notifications: Int
    /// The unread highlight count.
    let highlights: Int
}
