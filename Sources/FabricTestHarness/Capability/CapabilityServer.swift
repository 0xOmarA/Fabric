package import FabricCore
package import FabricJSON
package import Foundation
internal import Synchronization

/// The server side of a capability test (PLAN W15.2; docs/TESTING.md section 2 "Servers"): a tenant of the test
/// process's shared tuwunel, a proxy listener for each composed app (every request of that app goes through its own),
/// the `Timeline` that settles the compositions together with their listeners, and the nio counterparts that stand for
/// the other people.
///
/// Each listener runs on its virtual clock with virtual long polls (`LongPollMode.virtual`), so no server timer fires on
/// real time and a `/sync` with no news stays parked until the test moves the time line. Each app joins the timeline
/// through its own listener (`join(_:through:)`), so the timeline compares each app's exchanges with the requests of its
/// listener alone; two apps through one listener would each be compared with the requests of both and never settle, so
/// a second join through a listener is refused. A counterpart talks to tuwunel straight, never through a listener: what
/// it writes reaches the compositions at the next settle, which notes the write at every listener first so every parked
/// long poll asks tuwunel again (`Timeline.settle()`).
///
/// A capability test reads an effect where a user of another client sees it: at a counterpart (its own sync,
/// `CapabilityCounterpart.messages(in:)`) and at tuwunel (`history(of:as:)`, the room's events as the server serves
/// them to a member).
///
/// ```swift
/// let server = try await CapabilityServer.open(test: "sendReachesNio()", file: #fileID)
/// let bob = try await server.counterpart(prefix: "bob")
/// let alice = try await server.registerUser(prefix: "alice")
/// let listener = try await server.openListener()     // the homeserver one app signs in to
/// let history = try await server.history(of: room, as: bob.account)
/// try await server.close()
/// ```
package final class CapabilityServer: Sendable {
    /// The test's share of the shared server.
    package let tenant: TestTenant
    /// The time line that settles the in-process compositions with their listeners and moves their clocks together.
    package let timeline: Timeline
    /// The counterparts started, stopped when the server closes.
    private let counterparts = Mutex<[NioPeer]>([])
    /// The listeners opened, in order, with how each closed once it did.
    private let listeners = Mutex<[OpenedListener]>([])

    /// A tenant of the shared `homeserver` server of `configuration` (tuwunel's standard one by default) named after
    /// `test` in `file`.
    package static func open(
        test: String, file: String, configuration: ServerConfiguration = .standard, homeserver: HomeserverKind = .tuwunel
    ) async throws(HarnessFailure) -> CapabilityServer {
        CapabilityServer(tenant: try await ServerFarm.shared.tenant(configuration, on: homeserver, test: test, file: file))
    }

    /// The only tenant of `instance`, a Synapse of the test's own (a seeded large account, options a shared server
    /// cannot take), named after `test` in `file`.
    package static func open(test: String, file: String, on instance: SynapseInstance) throws(HarnessFailure) -> CapabilityServer {
        CapabilityServer(tenant: TestTenant(server: try instance.farmServer(), naming: TenantNaming(test: "\(file)/\(test)", ordinal: 0)))
    }

    /// The only tenant of `instance`, a tuwunel of the test's own (a seeded large account), named after `test` in `file`.
    package static func open(test: String, file: String, on instance: TuwunelInstance) -> CapabilityServer {
        CapabilityServer(tenant: TestTenant(server: instance.farmServer(), naming: TenantNaming(test: "\(file)/\(test)", ordinal: 0)))
    }

    /// The server's parts.
    private init(tenant: TestTenant) {
        self.tenant = tenant
        timeline = Timeline()
    }

    /// A new proxy listener of the tenant on a virtual clock with virtual long polls: the homeserver one composed app
    /// signs in to, whose requests all go through it. `close()` closes it unless `close(_:)` did first.
    package func openListener() async throws(HarnessFailure) -> FaultProxy {
        let listener = try await tenant.proxy(clock: .virtual)
        listeners.withLock { $0.append(OpenedListener(proxy: listener)) }
        return listener
    }

    /// Joins `host`, a composition in this process, to the timeline through `listener`, which must be one of this
    /// server's and joined by no other running host: the timeline compares a host's exchanges with its listener's
    /// requests, so a shared listener would never let either settle. A listener whose host has ended (the app quit) may
    /// be joined again, by the agent that goes on using the homeserver the app signed in to.
    package func join(_ host: any TimelineHost, through listener: FaultProxy) async throws(CapabilityServerFailure) {
        let earlier = try listeners.withLock { (opened: inout [OpenedListener]) throws(CapabilityServerFailure) -> TimelineMember? in
            guard let index = opened.firstIndex(where: { $0.proxy.url == listener.url }) else {
                throw .notThisServers(listener.url)
            }
            if let joined = opened[index].host, !joined.hasEnded {
                throw .listenerShared(listener.url, joined: joined.name, joining: host.name)
            }
            opened[index].host = host
            return opened[index].member
        }
        // A listener whose host ended (the app quit) is joined again as the same clock: joined as a new member's own, the
        // timeline would move it once per member, twice as fast as every other clock.
        let member: TimelineMember
        if let earlier, let shared = try? await timeline.join(host, sharingListenerOf: earlier) {
            member = shared
        } else {
            member = await timeline.join(host, through: listener)
        }
        listeners.withLock { opened in
            if let index = opened.firstIndex(where: { $0.proxy.url == listener.url }) {
                opened[index].member = member
            }
        }
    }

    /// Closes `listener` (one `openListener()` opened) now: every request it still handles, held, black-holed or parked,
    /// is cancelled and its connection closed. How many requests it refused for carrying another tenant's token is read
    /// first, and `close()` reports it. A listener already closed is left as it is.
    package func close(_ listener: FaultProxy) async {
        let open = listeners.withLock { opened in
            opened.contains { $0.proxy.url == listener.url && $0.closed == nil }
        }
        guard open else {
            return
        }
        let closed: ListenerClose
        do throws(HarnessFailure) {
            closed = .read(try await listener.counters().foreignToken)
        } catch {
            closed = .unreadable(error)
        }
        await listener.stop()
        listeners.withLock { opened in
            if let index = opened.firstIndex(where: { $0.proxy.url == listener.url && $0.closed == nil }) {
                opened[index].closed = closed
            }
        }
    }

    /// Registers a user of the tenant (`TestTenant.registerUser(prefix:)`): the account a composition signs in as.
    package func registerUser(prefix: String) async throws(HarnessFailure) -> TestAccount {
        try await tenant.registerUser(prefix: prefix)
    }

    /// The extension folder every counterpart's nio peer loads: the capability tests' own commands (`Tests/Peers/capability`).
    static let peerExtensions = HarnessEnvironment.current.peersDirectory.appending(path: "capability", directoryHint: .isDirectory)

    /// Registers a user and logs a nio client in as it, straight at tuwunel: one other person of the test, with the
    /// capability tests' own commands (`peerExtensions`) and the peer commands of `extensions` (`mediaExtensions` for media).
    package func counterpart(prefix: String, extensions: [URL] = []) async throws(HarnessFailure) -> CapabilityCounterpart {
        let account = try await tenant.registerUser(prefix: prefix)
        let peer = try await NioPeer.start(account: account, homeserver: tenant.serverURL, extensions: [Self.peerExtensions] + extensions)
        counterparts.withLock { $0.append(peer) }
        return CapabilityCounterpart(nio: peer, server: self)
    }

    /// Sends an event of `type` with `content` into `room` straight at tuwunel as `account`'s registration device: for a
    /// user the composition signed in as, another device of the same user (the composition signs in with a device of its
    /// own). Its event.
    package func sendEvent(type: String, content: JSONValue, to room: RoomId, as account: TestAccount) async throws(HarnessFailure) -> EventId {
        let path = "/_matrix/client/v3/rooms/\(Self.escaped(room.rawValue))/send/\(Self.escaped(type))/cap-\(UUID().uuidString)"
        let answer = try await tenant.request(RawAdminRequest(method: .put, path: path, body: content), as: account).requiring(status: 200..<300, path: path)
        let document = try answer.document()
        return try Self.decoded("the event ID of a send") { () throws(JSONDecodingError) in
            try document.root.decode(EventId.self, at: "event_id")
        }
    }

    /// Joins `account` to `room` straight at tuwunel (a set-up step, not the capability under test).
    package func join(_ account: TestAccount, to room: RoomId) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/join/\(Self.escaped(room.rawValue))"
        _ = try await tenant.request(RawAdminRequest(method: .post, path: path, body: [:]), as: account).requiring(status: 200..<300, path: path)
    }

    /// The most `/messages` pages `history(of:as:)` reads by default: 5,000 events, far more than a capability test's
    /// room holds.
    package static let historyPageLimit = 50

    /// Every event of `room` the server serves `reader` (a member), oldest first, paged to the start with `/messages`, at
    /// most `pageLimit` pages of 100. A read that would ask for a page past the limit fails with
    /// `HarnessFailure.pagedPast` naming the room and the token it would have asked from, so paging that never reaches
    /// the start (a token that does not move, a server that keeps answering with events) fails the test at once instead
    /// of running until the run's time limit.
    package func history(of room: RoomId, as reader: TestAccount, pageLimit: Int = historyPageLimit) async throws(HarnessFailure) -> [CapabilityEvent] {
        let path = "/_matrix/client/v3/rooms/\(Self.escaped(room.rawValue))/messages"
        var collected: [CapabilityEvent] = []
        var from: String?
        var pages = 0
        repeat {
            if pages == pageLimit {
                throw .pagedPast(what: "the history of \(room.rawValue)", pages: pages, token: from ?? "")
            }
            pages += 1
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
            from = page.0.isEmpty ? nil : page.1
        } while from != nil
        return collected.reversed()
    }

    /// Every event of `room` the server serves `reader`, oldest first, as the server stores it (its type, sender and whole
    /// content), paged as `history(of:as:pageLimit:)` pages: the oracle of a test that must see everything the server can
    /// read of an event, not only its body.
    package func storedEvents(of room: RoomId, as reader: TestAccount, pageLimit: Int = historyPageLimit) async throws(HarnessFailure)
        -> [CapabilityStoredEvent]
    {
        let path = "/_matrix/client/v3/rooms/\(Self.escaped(room.rawValue))/messages"
        var collected: [CapabilityStoredEvent] = []
        var from: String?
        var pages = 0
        repeat {
            if pages == pageLimit {
                throw .pagedPast(what: "the stored events of \(room.rawValue)", pages: pages, token: from ?? "")
            }
            pages += 1
            var query = ["dir": "b", "limit": "100"]
            if let from {
                query["from"] = from
            }
            let response = try await tenant.request(RawAdminRequest(method: .get, path: path, query: query), as: reader)
                .requiring(status: 200..<300, path: path)
            let root = try response.document().root
            let page = try Self.decoded("the /messages page") { () throws(JSONDecodingError) in
                (
                    try root.member("chunk").elements().map { event throws(JSONDecodingError) in
                        CapabilityStoredEvent(
                            sender: try event.decode(UserId.self, at: "sender"), type: try event.decode(String.self, at: "type"),
                            stateKey: try event.decodeIfPresent(String.self, at: "state_key"), content: try event.member("content").value())
                    }, try root.decodeIfPresent(String.self, at: "end")
                )
            }
            collected += page.0
            from = page.0.isEmpty ? nil : page.1
        } while from != nil
        return collected.reversed()
    }

    /// Stops every counterpart and closes every listener still open; fails with `CapabilityServerFailure.foreignTokens`
    /// when the listeners together refused requests carrying another tenant's token, which only a leak between tests
    /// makes happen, and with `.listener` when a listener could not be read.
    package func close() async throws(CapabilityServerFailure) {
        let peers = counterparts.withLock { peers in
            defer { peers = [] }
            return peers
        }
        for peer in peers {
            await peer.stop()
        }
        for listener in listeners.withLock({ $0.map(\.proxy) }) {
            await close(listener)
        }
        var foreign = 0
        for closed in listeners.withLock({ $0.compactMap(\.closed) }) {
            switch closed {
            case .read(let count): foreign += count
            case .unreadable(let failure): throw .listener(failure)
            }
        }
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

    /// Syncs once without waiting and returns every message nio has received in `room` so far, oldest first, as nio
    /// decoded it: after the composition's send was acknowledged by the server, the message is in this list or the
    /// capability failed. The sync asks with `timeout` 0 (`NioPeer.syncOnce()`'s default), which tuwunel answers at once
    /// only because the standard configuration sets `client_sync_timeout_min = 0`: its default minimum would hold the
    /// request for seconds of real time.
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

/// One event as the server stores it (`CapabilityServer.storedEvents(of:as:)`).
package struct CapabilityStoredEvent: Sendable, Equatable {
    /// Its sender.
    package let sender: UserId
    /// Its type.
    package let type: String
    /// Its state key, for a state event.
    package let stateKey: String?
    /// Its whole content.
    package let content: JSONValue
}

/// Why a capability server refused a join or failed to close.
package enum CapabilityServerFailure: Error, Sendable, Equatable {
    /// The listeners refused this many requests that carried another tenant's access token.
    case foreignTokens(Int)
    /// A listener could not be read.
    case listener(HarnessFailure)
    /// A host joined through a listener this server did not open.
    case notThisServers(URL)
    /// A host joined through a listener another host already joined through: the hosts named.
    case listenerShared(URL, joined: String, joining: String)
}

/// A listener the server opened, the host that joined through it, and how it closed.
private struct OpenedListener: Sendable {
    /// The listener.
    let proxy: FaultProxy
    /// The host that joined the timeline through it last.
    var host: (any TimelineHost)?
    /// The timeline member that host joined as.
    var member: TimelineMember?
    /// How it closed, once it did.
    var closed: ListenerClose?
}

/// How a listener closed: the requests it refused for another tenant's token, or why that could not be read.
private enum ListenerClose: Sendable {
    /// It refused this many.
    case read(Int)
    /// Its counters could not be read.
    case unreadable(HarnessFailure)
}
