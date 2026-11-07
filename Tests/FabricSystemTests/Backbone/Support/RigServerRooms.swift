import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// Rooms and messages a `ProcessRig` test makes and reads directly at tuwunel, as the tenant's own users, never through
/// a host: the counterpart's side of the real-process set (docs/TESTING.md 2 "Processes"). Every call is one request
/// whose answer is the event it waits for, so nothing here polls or waits on time.
///
/// ```swift
/// let room = try await rig.room(createdBy: bob, joining: [alice])
/// let event = try await rig.post("hello", to: room, as: bob, transaction: "hello-1")
/// let bodies = try await rig.messages(in: room, as: alice).map(\.body)
/// ```
extension ProcessRig {
    /// A room `creator` creates with every member invited, each of whom then joins it.
    func room(createdBy creator: TestAccount, joining members: [TestAccount]) async throws -> RoomId {
        let created = try await tenant.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/createRoom",
                body: ["name": .string(tenant.name("Rig room")), "invite": .array(members.map { .string($0.userID.rawValue) })]),
            as: creator
        ).requiring(status: 200..<300, path: "createRoom")
        let room = try created.document().root.decode(RoomId.self, at: "room_id")
        await tenant.claim(room)
        for member in members {
            _ = try await tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: [:]), as: member)
                .requiring(status: 200..<300, path: "join")
        }
        return room
    }

    /// Sends a text message with `body` to `room` as `sender` under the transaction ID `transaction`; returns its
    /// event ID.
    @discardableResult
    func post(_ body: String, to room: RoomId, as sender: TestAccount, transaction: String) async throws -> EventId {
        let response = try await tenant.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/send/m.room.message/\(transaction)",
                body: ["msgtype": "m.text", "body": .string(body)]),
            as: sender
        ).requiring(status: 200..<300, path: "send")
        return try response.document().root.decode(EventId.self, at: "event_id")
    }

    /// The newest 100 text messages of `room` as `viewer` reads them from the server, oldest first.
    func messages(in room: RoomId, as viewer: TestAccount) async throws -> [ServerMessage] {
        let response = try await tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/messages", query: ["dir": "b", "limit": "100"]), as: viewer
        ).requiring(status: 200..<300, path: "messages")
        let chunk = try response.document().root.member("chunk").elements()
        return chunk.reversed().compactMap { event in
            guard (try? event.decode(String.self, at: "type")) == "m.room.message", let content = try? event.member("content") else {
                return nil
            }
            return ServerMessage(
                event: (try? event.decode(String.self, at: "event_id")) ?? "", sender: (try? event.decode(String.self, at: "sender")) ?? "",
                body: try? content.decode(String.self, at: "body"),
                transaction: try? event.member("unsigned").decode(String.self, at: "transaction_id"))
        }
    }

    /// The current state of `room` as `viewer` reads it from the server (`GET /state`), one entry per state event.
    func state(of room: RoomId, as viewer: TestAccount) async throws -> [ServerStateEvent] {
        let response = try await tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state"), as: viewer
        ).requiring(status: 200..<300, path: "state")
        return try response.document().root.elements().map { event in
            ServerStateEvent(
                type: try event.decode(String.self, at: "type"), stateKey: try event.decode(String.self, at: "state_key"),
                event: try event.decode(String.self, at: "event_id"))
        }
    }
}

/// One state event of a room's current state as the server returns it in `/state`.
struct ServerStateEvent: Sendable, Equatable {
    /// The event type.
    let type: String
    /// The state key.
    let stateKey: String
    /// The event ID.
    let event: String
}

/// One text message as the server returns it in `/messages`.
struct ServerMessage: Sendable, Equatable {
    /// The event ID.
    let event: String
    /// The sender's user ID.
    let sender: String
    /// The body, `nil` when the content has none.
    let body: String?
    /// The transaction ID the server shows the sender's own device, `nil` for everyone else.
    let transaction: String?
}

extension ProcessRigHost {
    /// The listener's log index of the host's current long poll, the newest `/sync` parked there now, which a message
    /// sent next answers: once a settle returned, the news of every write made before it was consumed, so only a write
    /// after it ends that poll (CR-W13-165). An older one still in flight is a poll the host abandoned at a yield, which
    /// the listener keeps parked until its own clock ends it (`Timeline`); a host with no `/sync` in flight fails the
    /// test, since what it would wait for is then unknown. Read it after a settle.
    func parkedPoll() async throws -> Int {
        let parked = try await listener.log().filter { $0.path == SystemSync.path && $0.progress == .inFlight }
        guard let poll = parked.map(\.index).max() else {
            throw HarnessFailure.malformed(what: "\(name)'s parked long polls", reason: "no /sync in flight")
        }
        return poll
    }

    /// Waits until the listener finished the `/sync` at log index `poll` (tuwunel answered it with the news a test sent),
    /// so the host has the answer on its way; the rig's next settle waits until the host consumed it.
    func waitForAnswer(to poll: Int) async throws {
        _ = try await listener.finishedLog(since: poll) { $0.index == poll }
    }
}
