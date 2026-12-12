import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricNet
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The app role's history pagination as the composed window's account surface holds it (`AccountSurface.pagination`, the
/// `LeasePagination` every timeline and thread view of the account asks): a room page and a thread gap's `/relations`
/// page both reach the runtime's controller (`AccountRuntime.paginationController`) and decrypt over the lease owner's
/// sources (EI 1.20, 1.22; DC 7.4, 8.5). The runtime's own controller has its tests in FabricRuntimeTests; these fail
/// when the app role builds its own controller over detached sources again, which classified every paged event
/// `unknown` and asked for no key, when the lease never hands a thread gap to the runtime's `ThreadLoader`, or when that
/// loader settles its pages apart from the owner's decryption.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LeasePaginationCompositionTests {
    /// The thread of `$thread-root` holds `[gap, r1, gap, r4]`, its newer gap running from sync token `thread-s2` back
    /// to `thread-s1`. A thread view's demand for that gap goes through the lease to the runtime's `ThreadLoader`
    /// (DC 7.4, 8.5): one `GET /relations/{root}` backwards from `thread-s2` to `thread-s1`, the page's replies
    /// placed oldest first between the gap and `r4`, and the gap left open with the page's `next_batch` as its newer
    /// side. A lease that answers thread gaps as not owned, or a controller that never reaches `/relations`, fails it.
    @Test func threadGapDemandFillsTheGapThroughTheRuntimesThreadLoader() async throws {
        // Arrange
        let thread = try ThreadHistory(room: try RoomId("!threaded:fabric.test"))
        let open = try await OpenWindow.launch(rooms: 0) { scene, account in
            try await thread.place(in: scene, account: account.key)
            try await scene.installCrossSignedOwnDevice(account: account.key, thisMac: .unverified)
        }
        open.scene.transport.answer(.get, thread.relationsPath, status: 200, body: thread.page)
        let gaps = try await thread.gaps(in: open.scene, account: open.account.key)
        await open.waitUntilOwned()

        // Act
        let target = try VisibleItemTarget(2)
        let pagination = open.session.surface.pagination
        let result = await open.scene.settled { await pagination.paginate(.threadGap(gaps.newer, targetReplies: target)) }
        let requests = open.scene.transport.requests(.get, thread.relationsPath)
        let order = try await thread.order(in: open.scene, account: open.account.key)
        let tokens = try await thread.tokens(of: gaps.newer, in: open.scene, account: open.account.key)
        await open.close()

        // Assert
        #expect(result.placedReplies == 2)
        #expect(requests.map(RelationsQuery.init) == [RelationsQuery(from: "thread-s2", to: "thread-s1")])
        #expect(requests.first?.authorization == .bearer(AppScene.accessToken))
        #expect(order == [gaps.olderItem, thread.first.rawValue, gaps.newerItem, thread.second.rawValue, thread.encrypted.rawValue, thread.latest.rawValue])
        #expect(tokens == ThreadGapTokens(from: "thread-r0", to: "thread-s1"))
    }

    /// Bob's reply `r3` on the thread page is encrypted by a Megolm session this device never received, though the user
    /// was joined and the device received since before it was sent: the fill records `keyNotYetReceived`, as sync would
    /// (EI 1.20). The account's phone is cross-signed but this Mac is not verified yet, and an own device answers only a
    /// verified one, so no key request is opened and the reply reads as that plain reason, never as being asked for
    /// (EI 1.22). A thread loader whose settlement decrypts over detached sources records `unknown` instead.
    @Test func encryptedThreadReplyIsClassifiedFromTheOwnersSources() async throws {
        // Arrange
        let thread = try ThreadHistory(room: try RoomId("!sealed-thread:fabric.test"))
        let open = try await OpenWindow.launch(rooms: 0) { scene, account in
            try await thread.place(in: scene, account: account.key)
        }
        open.scene.transport.answer(.get, thread.relationsPath, status: 200, body: thread.page)
        let gaps = try await thread.gaps(in: open.scene, account: open.account.key)
        await open.waitUntilOwned()

        // Act
        let target = try VisibleItemTarget(2)
        let pagination = open.session.surface.pagination
        let result = await open.scene.settled { await pagination.paginate(.threadGap(gaps.newer, targetReplies: target)) }
        let reason = try await SharedHistoryRoom.reason(of: thread.encrypted, in: open.scene, account: open.account.key)
        let session = thread.session
        let keyRequests = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try snapshot.query(KeyRequestsOfSession.all, session).first ?? 0
        }
        await open.close()

        // Assert
        #expect(result.placedReplies == 2)
        #expect(reason == .keyNotYetReceived)
        #expect(keyRequests == 0)
    }

    /// The user has been in a shared-history room since before Bob's message, this device received since before it was
    /// sent and no key backup exists, so the room page the lease hands to the runtime's controller, which brings Bob's
    /// message whose session never arrived, records `keyNotYetReceived` and the key request of its session in the same
    /// commit. This Mac is verified and the account's phone is cross-signed, so the phone is asked, and while it is
    /// the message reads as its key being asked for (EI 1.22); a controller over detached sources records `unknown` and
    /// requests nothing. The test waits only on events: the ownership change and the page's own answer.
    @Test func aRoomPageThroughTheLeaseRecordsAMissingKeyAndItsRequest() async throws {
        // Arrange
        let room = try RoomId("!paged:fabric.test")
        let history = try EncryptedHistory(room: room)
        let open = try await OpenWindow.launch(rooms: 0) { scene, account in
            try await history.place(in: scene, account: account.key)
            try await scene.installCrossSignedOwnDevice(account: account.key, thisMac: .verified)
        }
        open.scene.transport.answer(.get, "/_matrix/client/v3/rooms/\(room.rawValue)/messages", status: 200, body: history.page)
        let gap = try #require(try await history.gap(in: open.scene, account: open.account.key))
        await open.waitUntilOwned()

        // Act
        let target = try VisibleItemTarget(50)
        let pagination = open.session.surface.pagination
        let result = await open.scene.settled { await pagination.paginate(.visibleGap(gap, targetVisibleItems: target)) }
        let reason = try await history.reason(in: open.scene, account: open.account.key)
        let session = history.session
        let keyRequests = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try snapshot.query(KeyRequestsOfSession.all, session).first ?? 0
        }
        await open.close()

        // Assert
        #expect(result.paged)
        #expect(reason == .askingOtherDevices(.keyNotYetReceived))
        #expect(keyRequests == 1)
    }
}

/// A shared-history room the account's user and Bob joined, one message of the user's at the live end after a limited
/// sync (so a gap lies before it), and the `/messages` page that fills the gap: Bob's message encrypted by a Megolm
/// session the user never received.
private struct EncryptedHistory: Sendable {
    /// Bob.
    static let bob = SharedHistoryRoom.bob

    /// The room.
    let room: RoomId
    /// The `/messages` answer as JSON text: Bob's encrypted message, with no `end`, so the page reaches the room's start.
    let page: String
    /// Bob's message.
    let paged: EventId
    /// The Megolm session ID of Bob's message.
    let session: String

    /// The history of `room`.
    init(room: RoomId) throws {
        self.room = room
        paged = try EventId("$paged-encrypted")
        let sealed = try NeverSharedSession()
        session = sealed.id
        let event = try sealed.event(paged, from: Self.bob, in: room, at: 1_700_000_200_000, relation: nil)
        let answer: JSONValue = ["start": "paged-p0", "chunk": .array([event])]
        page = String(decoding: answer.encoded(), as: UTF8.self)
    }

    /// Joins the room with its state, places the user's message after a limited sync, and records that this device has
    /// received since 1,000 ms, as an earlier owner of `account` would have before the app launches.
    func place(in scene: AppScene, account: AccountKey) async throws {
        let owner = AppScene.me
        try await SharedHistoryRoom.join(room, tag: "paged", in: scene, account: account)
        try await SharedHistoryRoom.placeAfterLimitedSync(
            [#"{"event_id":"$paged-live","type":"m.room.message","sender":"\#(owner.rawValue)","origin_server_ts":1700000300000,"content":{"msgtype":"m.text","body":"live"}}"#],
            prevBatch: "paged-p0", in: room, scene: scene, account: account)
        try await SharedHistoryRoom.receiveSince(1_000, in: scene, account: account)
    }

    /// The gap before the user's message.
    func gap(in scene: AppScene, account: AccountKey) async throws -> GapID? {
        let room = self.room
        let gaps = try await scene.read(account) { snapshot throws(StoreFailure) in try snapshot.query(MainGapsOfRoom.all, room.rawValue) }
        return try gaps.first.map { try GapID($0) }
    }

    /// The undecryptable reason recorded for Bob's message; `nil` when it has none.
    func reason(in scene: AppScene, account: AccountKey) async throws -> UndecryptableReason? {
        try await SharedHistoryRoom.reason(of: paged, in: scene, account: account)
    }
}

/// The account's user and Bob in a shared-history room, as an earlier owner of the account stored it before the app
/// launches: the room's state, events merged at its live end after a limited sync, and the instant since which this
/// device has received room keys.
private enum SharedHistoryRoom {
    /// Bob.
    static let bob = try! UserId("@bob:fabric.test")

    /// Joins `room` with its create, name, `shared` history visibility and the user's and Bob's joins, event IDs
    /// prefixed with `tag`.
    static func join(_ room: RoomId, tag: String, in scene: AppScene, account: AccountKey) async throws {
        let owner = AppScene.me
        var state = [
            try AppScene.event(#"{"event_id":"$\#(tag)-create","type":"m.room.create","state_key":"","sender":"@bob:fabric.test","origin_server_ts":1700000000000,"content":{"room_version":"11"}}"#, in: room),
            try AppScene.event(#"{"event_id":"$\#(tag)-name","type":"m.room.name","state_key":"","sender":"@bob:fabric.test","origin_server_ts":1700000000000,"content":{"name":"\#(tag)"}}"#, in: room),
            try AppScene.event(
                #"{"event_id":"$\#(tag)-visibility","type":"m.room.history_visibility","state_key":"","sender":"@bob:fabric.test","origin_server_ts":1700000000000,"content":{"history_visibility":"shared"}}"#,
                in: room),
        ]
        for (index, user) in [owner, bob].enumerated() {
            state.append(
                try AppScene.event(
                    #"{"event_id":"$\#(tag)-member\#(index)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
                    in: room))
        }
        let delta = RoomDelta(
            room: room, section: .join,
            state: .after(StateBlock(events: state), scope: .complete(types: StateTypeSelection(types: .all, members: .complete))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: owner)
        try await scene.writeAsOwner(of: account, projections: true) { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Merges `events` (JSON text, oldest first) at the live end of `room` as a limited sync batch whose `prev_batch`
    /// is `prevBatch`, so a gap lies before them.
    static func placeAfterLimitedSync(_ events: [String], prevBatch: String, in room: RoomId, scene: AppScene, account: AccountKey) async throws {
        let batch = try events.map { json throws -> BatchEvent in
            guard case .valid(let event, let raw) = try AppScene.event(json, in: room) else {
                throw HistorySetupError.undecodable(json)
            }
            return BatchEvent(event, raw: raw.bytes)
        }
        let edges = SyncTimelineEdges(
            limited: .limited, prevBatch: try PaginationToken(prevBatch), requestedLimit: try TimelineLimit(batch.count), since: try SyncToken("\(prevBatch)-since"),
            epoch: 1)
        let merged = try ServerOrderedBatch(room: room, events: batch, arrival: .liveSync, edges: .sync(edges))
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        try await scene.writeAsOwner(of: account, projections: true, origin: origin) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(edges, eventCount: merged.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                guard case .applied = try TimelineMerge.apply(merged, at: .liveEnd, evidence: evidence, in: &txn) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a live-end merge found no site"))
                }
            }
        }
    }

    /// Records that this device has received room keys since `milliseconds`.
    static func receiveSince(_ milliseconds: Int64, in scene: AppScene, account: AccountKey) async throws {
        try await scene.writeAsOwner(of: account, projections: false) { txn throws(StoreFailure) in
            try txn.execute(DeviceSinceStatement.set, milliseconds, effect: .bookkeeping)
        }
    }

    /// The undecryptable reason recorded for `event`; `nil` when it has none.
    static func reason(of event: EventId, in scene: AppScene, account: AccountKey) async throws -> UndecryptableReason? {
        try await scene.read(account) { snapshot throws(StoreFailure) -> UndecryptableReason? in
            guard case .interned(let reference) = try snapshot.lookup(event),
                case .undecryptable(let reason) = try DecryptedPayloadReader().read(reference.nid, in: snapshot)
            else {
                return nil
            }
            return reason
        }
    }
}

/// A Megolm session whose key the account never received, so every event it encrypts stays undecryptable until a key
/// request is answered.
private struct NeverSharedSession: Sendable {
    /// The session.
    private let outbound: MegolmOutboundState
    /// Its session ID.
    var id: String {
        outbound.sessionId.value
    }

    /// A new session.
    init() throws {
        outbound = try Megolm.newOutbound()
    }

    /// The JSON of `event`, a text message `sender` sent to `room` at `timestamp` encrypted by this session, with the
    /// cleartext `m.relates_to` `relation` when given.
    func event(_ event: EventId, from sender: UserId, in room: RoomId, at timestamp: Int64, relation: JSONValue?) throws -> JSONValue {
        let payload: JSONValue = ["type": "m.room.message", "content": ["msgtype": "m.text", "body": "never readable"], "room_id": room.jsonValue()]
        let encryption = try Megolm.encrypt(outbound, payload.encoded())
        let encrypted = EncryptedEventContent(
            payload: .megolm(MegolmCiphertext(ciphertext: encryption.message.base64, sessionId: try FabricCore.MegolmSessionId(outbound.sessionId.value))))
        guard case .object(let fields) = encrypted.jsonValue() else {
            throw HistorySetupError.undecodable(event.rawValue)
        }
        let content = JSONObject(members: fields.members + (relation.map { [JSONObject.Member(key: "m.relates_to", value: $0)] } ?? []))
        return .object(
            JSONObject(members: [
                JSONObject.Member(key: "event_id", value: .string(event.rawValue)),
                JSONObject.Member(key: "room_id", value: room.jsonValue()),
                JSONObject.Member(key: "sender", value: .string(sender.rawValue)),
                JSONObject.Member(key: "type", value: "m.room.encrypted"),
                JSONObject.Member(key: "origin_server_ts", value: .number(JSONNumber(timestamp))),
                JSONObject.Member(key: "content", value: .object(content)),
            ]))
    }
}

/// Bob's thread in a shared-history room: the root and replies `r1` and `r4` merged at the live end, each reply appended
/// to the thread's live end by its own sync batch (`thread-s1`, then `thread-s2` after the room's live end gained a
/// gap), so the thread holds `[gap, r1, gap, r4]`; and the `/relations` page that fills the newer gap: `r3`, encrypted
/// by a session the user never received, and `r2`, newest first, with `next_batch` `thread-r0`.
private struct ThreadHistory: Sendable {
    /// The room.
    let room: RoomId
    /// The root.
    let root: EventId
    /// `r1`, the reply before the newer gap.
    let first: EventId
    /// `r2`, the page's plaintext reply.
    let second: EventId
    /// `r3`, the page's encrypted reply.
    let encrypted: EventId
    /// `r4`, the reply after the newer gap.
    let latest: EventId
    /// The Megolm session ID of `r3`.
    let session: String
    /// The `/relations` answer as JSON text.
    let page: String

    /// The thread in `room`.
    init(room: RoomId) throws {
        self.room = room
        root = try EventId("$thread-root")
        first = try EventId("$thread-r1")
        second = try EventId("$thread-r2")
        encrypted = try EventId("$thread-r3")
        latest = try EventId("$thread-r4")
        let sealed = try NeverSharedSession()
        session = sealed.id
        let relation: JSONValue = ["rel_type": "m.thread", "event_id": .string(root.rawValue)]
        let sealedReply = try sealed.event(encrypted, from: SharedHistoryRoom.bob, in: room, at: 1_700_000_130_000, relation: relation)
        let plainReply = try Self.reply(second, in: room, at: 1_700_000_120_000, root: root)
        let answer: JSONValue = ["chunk": .array([sealedReply, plainReply]), "next_batch": "thread-r0"]
        page = String(decoding: answer.encoded(), as: UTF8.self)
    }

    /// The path of the thread's `/relations` requests, as the wire sees it: no relation type, so the relations to the
    /// replies come with them (DC 8.5 "Filling").
    var relationsPath: String {
        "/_matrix/client/v1/rooms/\(room.rawValue)/relations/\(root.rawValue)"
    }

    /// Joins the room, merges the root, `r1` and `r4`, appends the replies to the thread as two sync batches would, and
    /// records that this device has received since 1,000 ms.
    func place(in scene: AppScene, account: AccountKey) async throws {
        let room = self.room
        try await SharedHistoryRoom.join(room, tag: "thread", in: scene, account: account)
        let events = [
            try Self.reply(root, in: room, at: 1_700_000_100_000, root: nil),
            try Self.reply(first, in: room, at: 1_700_000_110_000, root: root),
            try Self.reply(latest, in: room, at: 1_700_000_140_000, root: root),
        ].map { String(decoding: $0.encoded(), as: UTF8.self) }
        // The room must have a real gap too. A continuous room batch proves that r1 and r4
        // are adjacent, so the thread loader can close the gap locally without a request.
        try await SharedHistoryRoom.placeAfterLimitedSync(Array(events.prefix(2)), prevBatch: "thread-p0", in: room, scene: scene, account: account)
        try await SharedHistoryRoom.placeAfterLimitedSync(Array(events.suffix(1)), prevBatch: "thread-p3", in: room, scene: scene, account: account)
        let earlier = ThreadLiveReply(event: first, root: root)
        let later = ThreadLiveReply(event: latest, root: root)
        let firstBatch = try SyncToken("thread-s1")
        let secondBatch = try SyncToken("thread-s2")
        try await scene.writeAsOwner(of: account, projections: true) { txn throws(StoreFailure) in
            try ThreadOrder.appendLive([earlier], batch: ThreadLiveBatch(room: room, nextBatch: firstBatch, liveGapSequence: 0), in: &txn)
            try ThreadOrder.appendLive([later], batch: ThreadLiveBatch(room: room, nextBatch: secondBatch, liveGapSequence: 1), in: &txn)
        }
        try await SharedHistoryRoom.receiveSince(1_000, in: scene, account: account)
    }

    /// The thread's two gaps.
    func gaps(in scene: AppScene, account: AccountKey) async throws -> ThreadGaps {
        let rows = try await scene.read(account) { snapshot throws(StoreFailure) in try snapshot.query(ThreadGapRows.all, NoBindings()) }
        guard rows.count == 2 else {
            throw HistorySetupError.threadGaps(rows.count)
        }
        return ThreadGaps(older: try ThreadGapID(rows[0]), newer: try ThreadGapID(rows[1]))
    }

    /// The thread's items in order: event IDs and `gap:<id>`.
    func order(in scene: AppScene, account: AccountKey) async throws -> [String] {
        let root = self.root.rawValue
        return try await scene.read(account) { snapshot throws(StoreFailure) in try snapshot.query(ThreadItemsProbe.ofRoot, root) }
    }

    /// The tokens of `gap`; `nil` when it no longer exists.
    func tokens(of gap: ThreadGapID, in scene: AppScene, account: AccountKey) async throws -> ThreadGapTokens? {
        try await scene.read(account) { snapshot throws(StoreFailure) in try snapshot.query(ThreadGapTokensProbe.byID, gap.value).first }
    }

    /// The JSON of Bob's text message `event` at `timestamp`, a reply in the thread of `root` when given.
    private static func reply(_ event: EventId, in room: RoomId, at timestamp: Int64, root: EventId?) throws -> JSONValue {
        var content: JSONObject = JSONObject(members: [
            JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string("message \(event.rawValue)")),
        ])
        if let root {
            content = JSONObject(members: content.members + [JSONObject.Member(key: "m.relates_to", value: ["rel_type": "m.thread", "event_id": .string(root.rawValue)])])
        }
        return .object(
            JSONObject(members: [
                JSONObject.Member(key: "event_id", value: .string(event.rawValue)),
                JSONObject.Member(key: "room_id", value: room.jsonValue()),
                JSONObject.Member(key: "sender", value: .string(SharedHistoryRoom.bob.rawValue)),
                JSONObject.Member(key: "type", value: "m.room.message"),
                JSONObject.Member(key: "origin_server_ts", value: .number(JSONNumber(timestamp))),
                JSONObject.Member(key: "content", value: .object(content)),
            ]))
    }
}

/// The two gaps of a `ThreadHistory`'s thread.
private struct ThreadGaps: Sendable {
    /// The gap before `r1`, with no older side.
    let older: ThreadGapID
    /// The gap between `r1` and `r4`, from `thread-s2` back to `thread-s1`.
    let newer: ThreadGapID

    /// The older gap as `ThreadHistory.order` shows it.
    var olderItem: String {
        "gap:\(older.value)"
    }

    /// The newer gap as `ThreadHistory.order` shows it.
    var newerItem: String {
        "gap:\(newer.value)"
    }
}

/// A thread gap's tokens.
private struct ThreadGapTokens: Sendable, Equatable, SQLRowDecodable {
    /// `from_token`, the newer side.
    let from: String
    /// `to_token`, the older side when known.
    let to: String?

    /// Tokens from their values.
    init(from: String, to: String?) {
        self.from = from
        self.to = to
    }

    /// Decodes `from_token, to_token`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        from = try row.text(0)
        to = try row.optionalText(1)
    }
}

/// What a `/relations` request asked for: its `from`, `to`, `dir` and `limit`.
private struct RelationsQuery: Sendable, Equatable {
    /// `from`.
    let from: String?
    /// `to`.
    let to: String?
    /// `dir`.
    let dir: String?
    /// `limit`.
    let limit: String?

    /// The request a thread fill should send: backward, 50 replies.
    init(from: String, to: String?) {
        self.from = from
        self.to = to
        dir = "b"
        limit = "50"
    }

    /// The query of a request the wire saw.
    init(_ request: SeenRequest) {
        from = request.query("from")
        to = request.query("to")
        dir = request.query("dir")
        limit = request.query("limit")
    }
}

/// Every thread gap's rowid, oldest first.
private enum ThreadGapRows: StoreQuery {
    /// Every gap.
    case all

    /// Nothing.
    typealias Bindings = NoBindings
    /// One rowid.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT gap_id FROM thread_gap ORDER BY gap_id" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A thread gap's tokens.
private enum ThreadGapTokensProbe: StoreQuery {
    /// By ID.
    case byID

    /// The gap.
    typealias Bindings = Int64
    /// The tokens.
    typealias Row = ThreadGapTokens

    /// The SQL.
    var sql: StaticString { "SELECT from_token, to_token FROM thread_gap WHERE gap_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A thread's items in order.
private enum ThreadItemsProbe: StoreQuery {
    /// By the root's event ID.
    case ofRoot

    /// The root's event ID.
    typealias Bindings = String
    /// The event ID, or `gap:<id>`.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT COALESCE(er.event_id, 'gap:' || t.gap_id) FROM thread_item AS t
        LEFT JOIN event_ref AS er ON er.event_nid = t.event_nid
        WHERE t.root_nid = (SELECT event_nid FROM event_ref WHERE event_id = ?1)
        ORDER BY t.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Why a history could not be built.
private enum HistorySetupError: Error {
    /// A test event did not decode.
    case undecodable(String)
    /// The thread's live appends left this many thread gaps instead of two.
    case threadGaps(Int)
}

/// Sets `identity_binding.device_since`, the instant since which this device has received room keys.
private enum DeviceSinceStatement: StoreStatement {
    /// The update.
    case set

    /// Milliseconds.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "UPDATE identity_binding SET device_since = ? WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { SchemaModuleID("account") }
}

/// The gap items of a room's main timeline, in timeline order.
private enum MainGapsOfRoom: StoreQuery {
    /// By room ID.
    case all

    /// The room ID.
    typealias Bindings = String
    /// The gap ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT i.gap_id FROM timeline_item AS i
        JOIN timeline_sequence AS s ON s.sequence_id = i.sequence_id
        JOIN room_ref AS r ON r.room_nid = s.room_nid
        WHERE r.room_id = ?1 AND s.role = 1 AND i.gap_id IS NOT NULL ORDER BY i.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Counts the key requests of one Megolm session, in any state (EI 1.22: one row per session).
private enum KeyRequestsOfSession: StoreQuery {
    /// Every request of the session.
    case all

    /// The session ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM key_request WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { SchemaModuleID("e2ee") }
}

extension PaginationResult {
    /// Whether the demand fetched and placed pages.
    fileprivate var paged: Bool {
        if case .paged = self {
            return true
        }
        return false
    }

    /// The replies or events the demand's pages placed; `nil` when it placed no page.
    fileprivate var placedReplies: Int? {
        if case .paged(let report) = self {
            return report.placed
        }
        return nil
    }
}
