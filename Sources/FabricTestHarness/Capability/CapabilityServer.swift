package import FabricCore
internal import FabricJSON
package import Foundation
internal import Synchronization

/// The server side of a capability test (PLAN W15.2; docs/TESTING.md section 2 "Servers"): a tenant of the test
/// process's shared tuwunel, the one proxy listener every request of the composed app goes through, the `Timeline`
/// that settles the composition together with that listener, and the nio counterparts that stand for the other people.
///
/// The listener runs on its virtual clock with virtual long polls (`LongPollMode.virtual`), so no server timer fires on
/// real time and a `/sync` with no news stays parked until the test moves the time line. A counterpart talks to tuwunel
/// straight, never through the listener: what it writes reaches the composition at the next settle, which notes the
/// write at the listener first so every parked long poll asks tuwunel again (`Timeline.settle()`).
///
/// A capability test reads an effect where a user of another client sees it: at a counterpart (its own sync,
/// `CapabilityCounterpart.messages(in:)`) and at tuwunel (`history(of:as:)`, the room's events as the server serves
/// them to a member).
///
/// ```swift
/// let server = try await CapabilityServer.open(test: "sendReachesNio()", file: #fileID)
/// let bob = try await server.counterpart(prefix: "bob")
/// let alice = try await server.registerUser(prefix: "alice")
/// let history = try await server.history(of: room, as: bob.account)
/// try await server.close()
/// ```
package final class CapabilityServer: Sendable {
    /// The test's share of the shared server.
    package let tenant: TestTenant
    /// The proxy listener the composition's requests go through; its URL is the homeserver the app signs in to.
    package let listener: FaultProxy
    /// The time line that settles the in-process compositions with the listener and moves their clocks together.
    package let timeline: Timeline
    /// The counterparts started, stopped when the server closes.
    private let counterparts = Mutex<[NioPeer]>([])

    /// A tenant of the standard configuration's shared server named after `test` in `file`, with its listener.
    package static func open(test: String, file: String) async throws(HarnessFailure) -> CapabilityServer {
        let tenant = try await ServerFarm.shared.tenant(.standard, test: test, file: file)
        let listener = try await tenant.proxy(clock: .virtual)
        return CapabilityServer(tenant: tenant, listener: listener)
    }

    /// The server's parts.
    private init(tenant: TestTenant, listener: FaultProxy) {
        self.tenant = tenant
        self.listener = listener
        timeline = Timeline()
    }

    /// The address the composition signs in to: the listener's.
    package var homeserver: URL {
        listener.url
    }

    /// Registers a user of the tenant (`TestTenant.registerUser(prefix:)`): the account a composition signs in as.
    package func registerUser(prefix: String) async throws(HarnessFailure) -> TestAccount {
        try await tenant.registerUser(prefix: prefix)
    }

    /// The extension folder every counterpart's nio peer loads: the capability tests' own commands (`Tests/Peers/capability`).
    static let peerExtensions = HarnessEnvironment.current.peersDirectory.appending(path: "capability", directoryHint: .isDirectory)

    /// The EI peer extensions (`Tests/Peers/EI`): among them the cross-signing commands of `ext_ei_trust.py`, which a
    /// counterpart needs to publish an identity and sign its own device (`crossSignOwnDevice()`).
    package static let trustExtensions = HarnessEnvironment.current.peersDirectory.appending(path: "EI", directoryHint: .isDirectory)

    /// Registers a user and logs a nio client in as it, straight at tuwunel: one other person of the test, with the
    /// capability tests' own commands (`peerExtensions`) and the peer commands of `extensions` (`mediaExtensions` for media).
    package func counterpart(prefix: String, extensions: [URL] = []) async throws(HarnessFailure) -> CapabilityCounterpart {
        let account = try await tenant.registerUser(prefix: prefix)
        let peer = try await NioPeer.start(account: account, homeserver: tenant.serverURL, extensions: [Self.peerExtensions] + extensions)
        counterparts.withLock { $0.append(peer) }
        return CapabilityCounterpart(nio: peer, server: self)
    }

    /// Joins `account` to `room` straight at tuwunel (a set-up step, not the capability under test).
    package func join(_ account: TestAccount, to room: RoomId) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/join/\(Self.escaped(room.rawValue))"
        _ = try await tenant.request(RawAdminRequest(method: .post, path: path, body: [:]), as: account).requiring(status: 200..<300, path: path)
    }

    /// Every event of `room` the server serves `reader` (a member), oldest first, paged to the start with `/messages`.
    package func history(of room: RoomId, as reader: TestAccount) async throws(HarnessFailure) -> [CapabilityEvent] {
        let path = "/_matrix/client/v3/rooms/\(Self.escaped(room.rawValue))/messages"
        var collected: [CapabilityEvent] = []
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
                collected.append(try CapabilityEvent(json: event))
            }
            from = page.1
        } while from != nil
        return collected.reversed()
    }

    /// Stops every counterpart and the listener; fails with `CapabilityServerFailure.foreignTokens` when the listener
    /// refused a request carrying another tenant's token, which only a leak between tests makes happen.
    package func close() async throws(CapabilityServerFailure) {
        let peers = counterparts.withLock { peers in
            defer { peers = [] }
            return peers
        }
        for peer in peers {
            await peer.stop()
        }
        let foreign: Int
        do throws(HarnessFailure) {
            foreign = try await listener.counters().foreignToken
        } catch {
            await listener.stop()
            throw .listener(error)
        }
        await listener.stop()
        guard foreign == 0 else {
            throw .foreignTokens(foreign)
        }
    }

    /// `text` percent-encoded for one path segment.
    static func escaped(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }

    /// Runs a decoding step, a decoding error becoming the harness's malformed answer naming `what`.
    static func decoded<Value>(_ what: String, _ body: () throws(JSONDecodingError) -> Value) throws(HarnessFailure) -> Value {
        do {
            return try body()
        } catch {
            throw .malformed(what: what, reason: "\(error)")
        }
    }
}

/// One other person of a capability test: a nio client logged in straight at tuwunel, Fabric's oracle for what another
/// implementation sends and sees (ES 1.13.2).
package struct CapabilityCounterpart: Sendable {
    /// The nio peer.
    package let nio: NioPeer
    /// The server it lives on.
    private let server: CapabilityServer

    /// A counterpart over `nio` on `server`.
    init(nio: NioPeer, server: CapabilityServer) {
        self.nio = nio
        self.server = server
    }

    /// The account it acts as.
    package var account: TestAccount {
        nio.account
    }

    /// Its user.
    package var user: UserId {
        nio.account.userID
    }

    /// Creates a room (unencrypted unless `encryption` says otherwise) with `members` invited, and joins each of them
    /// straight at tuwunel: the room a test starts in.
    package func createRoom(named name: String, encryption: RoomEncryption = .plain, members: [TestAccount]) async throws(HarnessFailure) -> RoomId {
        let room = try await nio.createRoom(name: name, encryption: encryption, invite: members.map(\.userID))
        for member in members {
            try await server.join(member, to: room)
        }
        return room
    }

    /// Sends a text message into `room` straight at tuwunel; its event.
    package func sendText(_ body: String, to room: RoomId) async throws(HarnessFailure) -> EventId {
        try await nio.sendText(body, to: room)
    }

    /// Syncs once without waiting (`timeout` 1 ms at tuwunel) and returns every message nio has received in `room` so
    /// far, oldest first, as nio decoded it: after the composition's send was acknowledged by the server, the message
    /// is in this list or the capability failed.
    package func messages(in room: RoomId) async throws(HarnessFailure) -> [CapabilityEvent] {
        try await nio.syncOnce()
        var messages: [CapabilityEvent] = []
        for event in nio.peer.events(named: "room_message") {
            let data = event.data
            guard (try? data.decode(String.self, at: "room_id")) == room.rawValue else {
                continue
            }
            messages.append(
                try CapabilityServer.decoded("nio's room_message") { () throws(JSONDecodingError) in
                    CapabilityEvent(
                        event: try data.decode(EventId.self, at: "event_id"), sender: try data.decode(UserId.self, at: "sender"),
                        type: try data.decode(String.self, at: "type"), body: try data.decodeIfPresent(String.self, at: "body"))
                })
        }
        return messages
    }
}

/// One room event as tuwunel serves it or a counterpart received it: what a capability test compares with what the
/// composition shows.
package struct CapabilityEvent: Sendable, Equatable {
    /// The event.
    package let event: EventId
    /// Its sender.
    package let sender: UserId
    /// Its type.
    package let type: String
    /// Its content's `body`, when it has a string one.
    package let body: String?

    /// An event from its parts.
    package init(event: EventId, sender: UserId, type: String, body: String?) {
        self.event = event
        self.sender = sender
        self.type = type
        self.body = body
    }

    /// One event of a `/messages` chunk.
    init(json: JSONView) throws(HarnessFailure) {
        self = try CapabilityServer.decoded("an event of /messages") { () throws(JSONDecodingError) in
            CapabilityEvent(
                event: try json.decode(EventId.self, at: "event_id"), sender: try json.decode(UserId.self, at: "sender"),
                type: try json.decode(String.self, at: "type"), body: try json["content"]?.decodeIfPresent(String.self, at: "body"))
        }
    }
}

/// Why a capability server's close failed.
package enum CapabilityServerFailure: Error, Sendable {
    /// The listener refused this many requests that carried another tenant's access token.
    case foreignTokens(Int)
    /// The listener could not be read.
    case listener(HarnessFailure)
}
