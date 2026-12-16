import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestTime
import Foundation
import Synchronization

/// An account store for `@me:example.org` with the relations index registered and the writes that feed a room's pinned
/// list the way DC's pipeline does: the room joined from a complete state snapshot holding its `m.room.pinned_events`
/// (each later pin change a new snapshot of the same room), sync batches at the live end with their redactions
/// settled, the room's `m.tag` through the room account-data ingest, decryption results, and fetches by ID through the
/// production `EventLoader` over a scripted server.
///
/// Every helper commits one fenced transaction and returns its commit record, so a test can ask what each commit
/// marked.
final class PinsFixture: Sendable {
    /// The account.
    static let me = try! UserId("@me:example.org")
    /// The room's other member.
    static let alice = try! UserId("@alice:example.org")
    /// The power levels of a room where Alice is an admin and every other member has the defaults (state at 50).
    static let defaultPower = #"{"users":{"@alice:example.org":100}}"#

    /// The store.
    let schema: SchemaFixture
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// Decrypted payloads the plaintext source serves.
    let plaintexts: TestPlaintexts
    /// The scripted homeserver of fetches by ID.
    let server: PinnedEventServer
    /// The process clocks of the loader's commits and retries, which only the test moves.
    let clock: ManualTimeSource
    /// A counter that makes each state snapshot's pinned event unique.
    private let snapshots = Mutex(0)

    /// A fixture over its parts.
    private init(schema: SchemaFixture, writer: FencedWriter, readers: ReaderPool, plaintexts: TestPlaintexts, server: PinnedEventServer, clock: ManualTimeSource) {
        self.schema = schema
        self.writer = writer
        self.readers = readers
        self.plaintexts = plaintexts
        self.server = server
        self.clock = clock
    }

    /// A fresh store.
    static func make() async throws -> PinsFixture {
        let schema = try await SchemaFixture.templated()
        let plaintexts = TestPlaintexts()
        let registry = try ProjectionRegistry([RelationsIndex(ownUser: me, plaintext: plaintexts)])
        let lease = try await FileLeaseAcquirer(modules: schema.modules, build: BuildIdentity.buildNumber)
            .acquire(schema.store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: schema.store, lease: lease, registry: registry, sealing: schema.keys, feed: ChangeFeed())
        let clock = ManualTimeSource()
        return PinsFixture(
            schema: schema, writer: writer, readers: try schema.readers(), plaintexts: plaintexts,
            server: PinnedEventServer(receivedAt: clock.timeSource.continuousNow), clock: clock)
    }

    /// The clocks of the loader.
    var time: TimeSource {
        clock.timeSource
    }

    /// Runs `body` on a snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// The pins of `room` now.
    func pins(of room: RoomId) async throws -> RoomPins {
        let plaintexts = plaintexts
        return try await read { snapshot throws(StoreFailure) in try PinnedEventsReading(plaintext: plaintexts).pins(of: room, in: snapshot) }
    }

    /// The active server notices now.
    func notices() async throws -> ActiveServerNotices {
        let plaintexts = plaintexts
        return try await read { snapshot throws(StoreFailure) in try ActiveServerNoticesReading(plaintext: plaintexts).read(in: snapshot) }
    }

    /// Joins `room`, or gives it a new complete state, whose `m.room.pinned_events` content has `pinned` (a JSON array
    /// text) and whose power levels are `power`; `pinned` nil leaves the room without a pinned list.
    @discardableResult
    func setState(of room: RoomId, pinned: String?, power: String = defaultPower) async throws -> CommitRecord {
        let number = snapshots.withLock { count -> Int in
            count += 1
            return count
        }
        var state = try [
            RoomEvents.state("m.room.create", "", #"{"room_version":"11"}"#, id: "$create-\(room.rawValue)", in: room),
            RoomEvents.state("m.room.member", Self.alice.rawValue, #"{"membership":"join"}"#, id: "$alice-\(room.rawValue)", in: room),
            RoomEvents.state("m.room.power_levels", "", power, id: "$power\(number)-\(room.rawValue)", in: room),
            RoomEvents.state("m.room.member", Self.me.rawValue, #"{"membership":"join"}"#, id: "$me-\(room.rawValue)", in: room),
        ]
        if let pinned {
            state.append(try RoomEvents.state("m.room.pinned_events", "", #"{"pinned":\#(pinned)}"#, id: "$pins\(number)-\(room.rawValue)", in: room))
        }
        let delta = try RoomEvents.join(RoomEvents.fullSnapshot(state), in: room)
        return try await commit { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: Self.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Leaves `room`: a `rooms.leave` delta whose `state_after` holds the account's own `leave` membership, through the
    /// room state ingest; the room's state, pins and tags stay stored.
    @discardableResult
    func leave(_ room: RoomId) async throws -> CommitRecord {
        let leave = try RoomEvents.state(
            "m.room.member", Self.me.rawValue, #"{"membership":"leave"}"#, id: "$leave-\(room.rawValue)", sender: Self.me.rawValue, in: room)
        let delta = try RoomEvents.delta(.leave, RoomEvents.after([leave]), in: room)
        return try await commit { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: Self.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Merges `events` at the live end of `room` and settles their redactions, as the batch pipeline does.
    @discardableResult
    func sync(_ room: RoomId, _ events: [UnreadEvent]) async throws -> CommitRecord {
        let edges = SyncTimelineEdges(limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20), since: nil, epoch: 1)
        let batch = try ServerOrderedBatch(room: room, events: events.map(\.batchEvent), arrival: .liveSync, edges: .sync(edges))
        return try await commit { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(edges, eventCount: batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                switch try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn) {
                case .applied: break
                case .siteGone(let gap): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gap) gone"))
                }
                _ = try RedactionCascade(eraser: NoStoredPayloads()).settle(
                    stored: batch.events.map(\.id), room: room, rules: KnownRoomVersion.v11.rules, in: &txn)
            }
        }
    }

    /// Stores `room`'s `m.tag` naming `tags`, through the room account-data ingest.
    @discardableResult
    func tag(_ room: RoomId, _ tags: [String]) async throws -> CommitRecord {
        let members = tags.map { "\"\($0)\":{}" }.joined(separator: ",")
        let event = Decoded<AccountDataEvent>.decode(
            from: try JSONDocument.parse(Array(#"{"type":"m.tag","content":{"tags":{\#(members)}}}"#.utf8)).root)
        return try await commit { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try RoomAccountDataIngest.apply([event], room: room, account: Self.me, in: &txn)
            }
        }
    }

    /// Records the decrypted payload of `event` and marks `decryption` at it, as EI does when a key arrives.
    @discardableResult
    func decrypt(_ event: EventId, in room: RoomId, type: String, content: String) async throws -> CommitRecord {
        plaintexts.set(event, DecryptedRelationContent(type: type, content: RawJSON(bytes: Array(content.utf8)), version: [1]))
        return try await commit { txn throws(StoreFailure) in
            guard case .interned(let reference) = try txn.lookup(event) else {
                return
            }
            try txn.execute(TestUnreadSQL.touchEvent, reference.nid, effect: .changes([.decryption: [.event(room, event)]]))
        }
    }

    /// Fetches `event` of `room` by ID through a production `EventLoader`, as the owner's views do.
    func fetch(_ event: EventId, in room: RoomId) async -> EventLoad {
        let loader = EventLoader(
            sender: server, account: schema.store.account, readers: readers, writer: writer,
            settlement: FetchedEventSettlement(account: Self.me, payloads: NoStoredPayloads()), time: time)
        return await loader.load(event, in: room, trace: .random())
    }

    /// Runs `body` in one commit and returns its record.
    private func commit(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void) async throws -> CommitRecord {
        try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context, body).record
    }

    /// A message of Alice's with `body`.
    static func text(_ id: String, _ body: String = "pinned words") -> UnreadEvent {
        UnreadEvent(id: try! EventId(id), sender: alice, type: "m.room.message", stateKey: nil, content: #"{"msgtype":"m.text","body":"\#(body)"}"#)
    }

    /// A usage-limit server notice from Alice (the server's notice user in these tests).
    static func notice(_ id: String) -> UnreadEvent {
        UnreadEvent(id: try! EventId(id), sender: alice, type: "m.room.message", stateKey: nil, content: noticeContent)
    }

    /// The content of a usage-limit server notice with all four members.
    static let noticeContent =
        #"{"msgtype":"m.server_notice","body":"Monthly active user limit reached","server_notice_type":"m.server_notice.usage_limit_reached","admin_contact":"mailto:admin@example.org","limit_type":"monthly_active_user"}"#

    /// The redaction of `target`.
    static func redaction(_ id: String, of target: String) -> UnreadEvent {
        UnreadEvent(id: try! EventId(id), sender: alice, type: "m.room.redaction", stateKey: nil, content: #"{"redacts":"\#(target)"}"#)
    }

    /// The JSON of `event` in `room` as `GET /rooms/{roomId}/event/{eventId}` returns it.
    static func eventJSON(_ event: UnreadEvent, in room: RoomId) -> String {
        #"{"event_id":"\#(event.id.rawValue)","room_id":"\#(room.rawValue)","type":"\#(event.type)","sender":"\#(event.sender.rawValue)","origin_server_ts":1700000000000,"content":\#(event.content)}"#
    }
}

/// A homeserver of `GET /rooms/{roomId}/event/{eventId}` that answers each event as scripted and records the targets.
final class PinnedEventServer: RequestSender {
    /// How one event is answered.
    enum Answer: Sendable {
        /// 200 with this event JSON.
        case event(String)
        /// This failure.
        case failure(NetworkFailure)
    }

    /// The instant answers are received at, on the fixture's clock.
    private let receivedAt: ContinuousClock.Instant
    /// The answers by event ID.
    private let answers = Mutex<[String: Answer]>([:])
    /// The targets read.
    private let recorded = Mutex<[String]>([])

    /// A server answering nothing yet.
    init(receivedAt: ContinuousClock.Instant) {
        self.receivedAt = receivedAt
    }

    /// Answers requests for `event` with `answer`.
    func script(_ event: EventId, _ answer: Answer) {
        answers.withLock { $0[event.rawValue] = answer }
    }

    /// The targets read so far.
    var targets: [String] {
        recorded.withLock { $0 }
    }

    /// Answered like a read.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try perform(endpoint, trace: options.trace)
    }

    /// Records the read and answers it.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try perform(endpoint, trace: options.base.trace)
    }

    /// Answers by the event ID that ends the target; an unscripted event is not found.
    private func perform<E: Endpoint>(_ endpoint: E, trace: TraceID) throws(NetworkFailure) -> Received<E.Response> {
        let target = endpoint.target
        recorded.withLock { $0.append(target) }
        let event = target.split(separator: "/").last.map { String($0).removingPercentEncoding ?? String($0) } ?? ""
        switch answers.withLock({ $0[event] }) ?? .failure(.rejected(.notFound, status: 404)) {
        case .failure(let failure):
            throw failure
        case .event(let text):
            do throws(ResponseDecodingError) {
                let value = try E.decode(HTTPResponse(status: 200, body: .memory(Array(text.utf8))))
                return Received(value: value, receivedAt: receivedAt, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: trace, attempt: 1))
            } catch {
                throw .protocolViolation(error)
            }
        }
    }
}
