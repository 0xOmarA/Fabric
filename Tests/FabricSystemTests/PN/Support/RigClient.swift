import FabricAPI
import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestServer
import Foundation

/// The client-server calls PN's rig scenarios make as a user of the rig's server outside Fabric (PN 4.1: the second
/// session that reads elsewhere and marks rooms unread, and what the server holds): each one request on the in-process
/// server, which tells the rig of it as a stimulus, so a read that follows a settle sees the owner's final word.
struct RigClient: Sendable {
    /// The server.
    let server: MemoryHomeserver
    /// The user and device the calls are made as.
    let account: ModelAccount

    /// The JSON answer of `method` on `/_matrix/client/v3/<path>` with `query` and `body`; `nil` for a `404`; any other status
    /// outside 2xx, or a transport failure, throws.
    @discardableResult
    func call(_ method: FabricAPI.HTTPMethod, _ path: String, query: [QueryItem] = [], body: JSONValue? = nil) async throws -> JSONValue? {
        let request = ServerRequest(
            method, "/_matrix/client/v3/" + path, query: query, body: body.map { .bytes($0.encoded()) } ?? .empty,
            caller: .bearer(account.accessToken))
        guard case .answered(let answer) = await server.exchange(request) else {
            throw RigCatchUpFailure.refused(path)
        }
        if answer.status == 404 {
            return nil
        }
        guard (200..<300).contains(answer.status), let json = try? JSONDocument.parse(answer.body).root.value() else {
            throw RigCatchUpFailure.refused(path)
        }
        return json
    }

    /// Sends a read receipt of `type` (`m.read` or `m.read.private`) for `event` in `room`, unthreaded unless `thread`
    /// names a thread root (`main` for the main timeline).
    func receipt(_ event: EventId, in room: RoomId, type: String = "m.read", thread: String? = nil) async throws {
        let body: JSONValue = thread.map { ["thread_id": .string($0)] } ?? [:]
        try await call(.post, "rooms/\(RigPath.segment(room.rawValue))/receipt/\(type)/\(RigPath.segment(event.rawValue))", body: body)
    }

    /// Sets `m.marked_unread` on `room` (the room account data the spec defines, v1.12) to `unread`.
    func markUnread(_ room: RoomId, _ unread: Bool = true) async throws {
        try await call(.put, markedUnreadPath(room), body: ["unread": .bool(unread)])
    }

    /// The `unread` value of the user's `m.marked_unread` on `room` as the server holds it (false when absent, spec).
    func markedUnread(_ room: RoomId) async throws -> Bool {
        guard let value = try await call(.get, markedUnreadPath(room)) else {
            return false
        }
        return value.field("unread") == .bool(true)
    }

    /// The event of the user's own receipt of `type` in `room` as the server holds it: what an initial `/sync` of this
    /// device gives in the room's `m.receipt`; `nil` when there is none.
    func ownReceipt(in room: RoomId, type: String = "m.read") async throws -> EventId? {
        let sync = try await call(.get, "sync", query: [QueryItem(name: "timeout", value: "0")])
        let events = sync?.field("rooms")?.field("join")?.field(room.rawValue)?.field("ephemeral")?.field("events")?.arrayElements ?? []
        for event in events where event.field("type")?.textValue == "m.receipt" {
            for marked in event.field("content")?.objectMembers ?? [] where marked.value.field(type)?.field(account.userId.rawValue) != nil {
                return try EventId(marked.key.rawValue)
            }
        }
        return nil
    }

    /// The account-data path of `m.marked_unread` on `room`.
    private func markedUnreadPath(_ room: RoomId) -> String {
        "user/\(RigPath.segment(account.userId.rawValue))/rooms/\(RigPath.segment(room.rawValue))/account_data/m.marked_unread"
    }
}

extension CatchUpRig {
    /// The account's other device as a client of the server: its receipts and marks are what "read on another
    /// device" means to Fabric.
    var elsewhere: RigClient {
        RigClient(server: rig.server, account: otherAccount)
    }
}

extension InProcessPeer {
    /// Sends a text message that mentions `user` intentionally (`m.mentions`, spec 1.7), which
    /// `.m.rule.is_user_mention` highlights.
    @discardableResult
    func send(mention body: String, of user: UserId, in room: RoomId) async throws -> EventId {
        try await send(
            ["msgtype": "m.text", "body": .string("\(user.rawValue) \(body)"), "m.mentions": ["user_ids": [.string(user.rawValue)]]],
            type: "m.room.message", in: room)
    }

    /// Sends a reply with `body` in the thread of `root`.
    @discardableResult
    func send(threadReply body: String, root: EventId, in room: RoomId) async throws -> EventId {
        try await send(
            [
                "msgtype": "m.text", "body": .string(body),
                "m.relates_to": [
                    "rel_type": "m.thread", "event_id": .string(root.rawValue), "is_falling_back": true,
                    "m.in_reply_to": ["event_id": .string(root.rawValue)],
                ],
            ], type: "m.room.message", in: room)
    }

    /// Sends an edit of `original` whose new body is `body`.
    @discardableResult
    func send(editOf original: EventId, body: String, in room: RoomId) async throws -> EventId {
        try await send(
            [
                "msgtype": "m.text", "body": .string("* \(body)"), "m.new_content": ["msgtype": "m.text", "body": .string(body)],
                "m.relates_to": ["rel_type": "m.replace", "event_id": .string(original.rawValue)],
            ], type: "m.room.message", in: room)
    }

    /// Redacts `event` in `room`: an `m.room.redaction` naming it in its content, as room version 11 and later carry it.
    @discardableResult
    func redact(_ event: EventId, in room: RoomId) async throws -> EventId {
        try await send(["redacts": .string(event.rawValue)], type: "m.room.redaction", in: room)
    }

    /// Sends `count` text messages into `room`, one after another, the `i`-th reading `BurstText.text(prefix, i)`;
    /// returns their event IDs.
    func send(burst count: Int, prefix: String, in room: RoomId) async throws -> [EventId] {
        var events: [EventId] = []
        for index in 0..<count {
            events.append(try await send(text: BurstText.text(prefix, index), in: room))
        }
        return events
    }
}

extension HostRig {
    /// The root's one notification center, read from its journal file, whichever member wrote it.
    var center: CenterRecords {
        CenterRecords(file: root.appending(path: "notification-center.jsonl", directoryHint: .notDirectory))
    }

    /// The bodies of `room`'s messages at the server, with the content of each, in order: what reached the server.
    func serverMessages(in room: RoomId) -> [ModelEvent] {
        var found: [ModelEvent] = []
        for event in model.timeline(of: room) where event.type == "m.room.message" {
            found.append(event)
        }
        return found
    }
}

extension [ModelEvent] {
    /// The first event whose content's `body` is `body`.
    func first(body: String) -> ModelEvent? {
        for event in self where event.content.field("body")?.textValue == body {
            return event
        }
        return nil
    }
}

extension CenterRecords {
    /// The texts of `texts` whose notification is delivered now, from one read of the journal.
    func delivered(among texts: [String]) throws -> Set<String> {
        let delivered = try state().delivered
        var found: Set<String> = []
        for text in texts {
            for notification in delivered where notification.request.text.contains(text) {
                found.insert(text)
            }
        }
        return found
    }

    /// The presenter labels of every removal of each of `identifiers`, oldest first.
    func removers(of identifiers: [NotificationIdentifier]) throws -> [String] {
        var found: [String] = []
        for entry in try journal() {
            guard case .remove(let removed, presenter: let presenter) = entry else {
                continue
            }
            for identifier in identifiers where removed.contains(identifier) {
                found.append(presenter)
            }
        }
        return found
    }

    /// The adds of `identifier` journaled after the user dismissed it.
    func addsAfterDismissal(of identifier: NotificationIdentifier) throws -> Int {
        var dismissed = false
        var adds = 0
        for entry in try journal() {
            switch entry {
            case .dismiss(let dismissedIdentifier) where dismissedIdentifier == identifier: dismissed = true
            case .add(let request, build: _, presenter: _) where dismissed && request.identifier == identifier: adds += 1
            default: break
            }
        }
        return adds
    }
}

extension HostEndpoint {
    /// Publishes attention facts of an attentive user (key window, active session, input a second ago) looking at
    /// `room` of `account` at its live edge with `rows` visible for two seconds.
    func showRoom(_ room: RoomId, rows: [EventId], account: AccountKey, thread: EventId? = nil, liveEdge: String = "visible") async throws {
        var timeline: [JSONObject.Member] = [
            JSONObject.Member(key: "account", value: .string(account.rawValue)), JSONObject.Member(key: "room", value: .string(room.rawValue)),
            JSONObject.Member(key: "liveEdge", value: .string(liveEdge)),
            JSONObject.Member(key: "rows", value: .array(rows.map { ["event": .string($0.rawValue), "visibleSinceMilliseconds": -2_000] })),
        ]
        if let thread {
            timeline.append(JSONObject.Member(key: "thread", value: .string(thread.rawValue)))
        }
        _ = try await command(
            "attention",
            ["window": "keyAndVisible", "session": "active", "lastInputMilliseconds": -1_000, "timeline": .object(JSONObject(members: timeline))])
    }

    /// The user dismisses `identifier` in the shared center, through this host's `dismiss` line.
    func dismiss(_ identifier: NotificationIdentifier) async throws {
        _ = try await command("dismiss", ["identifier": .string(identifier.rawValue)])
    }
}

extension [CenterAdd] {
    /// The adds whose text does not contain `text`.
    func excluding(_ text: String) -> [CenterAdd] {
        var found: [CenterAdd] = []
        for add in self where !add.text.contains(text) {
            found.append(add)
        }
        return found
    }
}

extension RigTexts {
    /// `<prefix>-<n>-<suffix>` for each `n` of `numbers`, in order.
    static func numbered(_ prefix: String, suffix: String, _ numbers: ClosedRange<Int>) -> [String] {
        var texts: [String] = []
        for number in numbers {
            texts.append("\(prefix)-\(number)-\(suffix)")
        }
        return texts
    }

    /// The ID text of each of `rooms`, in order.
    static func identifiers(of rooms: [RoomId]) -> [String] {
        var found: [String] = []
        for room in rooms {
            found.append(room.rawValue)
        }
        return found
    }
}

extension SystemHost {
    /// `showRoom(_:rows:account:thread:liveEdge:)` for a scenario account (the guest suites' processes).
    func showRoom(_ room: RoomId, rows: [EventId], account: SystemAccount, thread: EventId? = nil, liveEdge: String = "visible") async throws {
        try await showRoom(room, rows: rows, account: account.key, thread: thread, liveEdge: liveEdge)
    }
}

/// Event ages as a real server reports them.
enum RigAges {
    /// Every event of a `/sync` and of a room read (`/messages`, `/context`) gets `unsigned.age` from the server's
    /// clock, as tuwunel computes it: what proves a message of a limited response's gap young, so it is live (PN 1.3.4).
    static func reportFromServerClock(_ server: MemoryHomeserver) {
        server.shape(.sync, .unsignedAge(.fromServerClock))
        server.shape(RequestPattern(.get, pathPrefix: "/_matrix/client/v3/rooms/"), .unsignedAge(.fromServerClock))
    }
}
