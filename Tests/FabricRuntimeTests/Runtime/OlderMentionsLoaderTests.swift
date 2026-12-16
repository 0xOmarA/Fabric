import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The Mentions list's older pages from the server (`AccountRuntime.olderMentionsLoader`, which the app keeps through
/// `LeaseOlderMentions`): a `GET /notifications?only=highlight` page stores each reported event unplaced and gives a
/// mention of a listed room a highlight record, in its thread when it is a thread reply, its room the notification's
/// (servers send the event without its own); a mention of a room outside the list gets none, nor an event whose own
/// `room_id` names another room, a page reported again adds nothing, an empty page ends the list whatever its token, and a server
/// without the endpoint says so.
@Suite(.scratchDirectory)
struct OlderMentionsLoaderTests {
    /// Bob.
    static let bob = try! UserId("@bob:fabric.test")
    /// The joined room.
    static let archive = try! RoomId("!archive:fabric.test")
    /// A room the account is not in.
    static let elsewhere = try! RoomId("!elsewhere:fabric.test")

    /// Only entries belonging to the archive survive. A reply can open its thread before the parent
    /// arrives, but must never use a parent that turns out to be in a different room.
    @Test func aPageOfServerMentionsIsRecordedOnceForListedRooms() async throws {
        // Arrange
        let unit = try await LoaderUnit.make()
        let root = try EventId("$root")
        let foreign = try EventId("$foreign")
        _ = try await unit.owner.writer.write(.commandImport(.random()), context: RuntimeUnit.context) { txn throws(StoreFailure) in
            _ = try txn.intern(foreign, receivedIn: txn.intern(Self.elsewhere))
        }
        let first: JSONValue = [
            "next_token": "page-2",
            "notifications": .array([
                Self.notification("$in-thread", in: Self.archive, at: 1_700_000_300_000, thread: "$root"),
                Self.notification("$cross-room", in: Self.archive, at: 1_700_000_280_000, thread: foreign.rawValue),
                Self.notification("$stranger", in: Self.elsewhere, at: 1_700_000_250_000),
                Self.notification("$mislabelled", in: Self.archive, at: 1_700_000_220_000, eventRoom: Self.elsewhere),
                Self.notification("$plain-mention", in: Self.archive, at: 1_700_000_200_000),
            ]),
        ]
        let server = NotificationsServer(pages: [first, first, ["next_token": "page-3", "notifications": []]])
        let loader = unit.owner.olderMentionsLoader(sender: server, time: unit.unit.environment.time)

        // Act
        let page = try await loader.page(from: nil, trace: .random())
        let again = try await loader.page(from: nil, trace: .random())
        let last = try await loader.page(from: "page-2", trace: .random())
        let recorded = try await unit.highlights()
        let activity = try await unit.activity()
        let queries = server.queries
        await unit.end()

        // Assert
        #expect(Self.counts(page) == OlderMentionsPage(reported: 5, added: 3, next: .more("page-2")))
        #expect(Self.counts(again) == OlderMentionsPage(reported: 5, added: 0, next: .more("page-2")))
        #expect(Self.counts(last) == OlderMentionsPage(reported: 0, added: 0, next: .end))
        #expect(page.version != nil && again.version.map { version in page.version.map { version > $0 } ?? false } == true)
        #expect(recorded == ["$in-thread in $root", "$cross-room in $foreign", "$plain-mention in main"])
        #expect(activity.groups.flatMap(\.members) == ["$in-thread", "$cross-room", "$plain-mention"])
        let targets: [ActivityTarget] = [
            .message(Self.archive, try EventId("$in-thread"), thread: root),
            .message(Self.archive, try EventId("$cross-room"), thread: nil),
            .message(Self.archive, try EventId("$plain-mention"), thread: nil),
        ]
        #expect(activity.groups.map(\.preview.target) == targets)
        #expect(activity.groups.map(\.open) == targets)
        #expect(activity.groups.allSatisfy { $0.unread == 0 && $0.preview.reasons == .otherHighlight })
        #expect(activity.badge == .none && activity.tabs.mentions == .none)
        #expect(queries.first == ["limit=20", "only=highlight"])
        #expect(queries.last == ["from=page-2", "limit=20", "only=highlight"])
    }

    /// A server without `/notifications` answers 404 `M_UNRECOGNIZED`: the page fails as `unsupported`, not as a network
    /// failure the list would offer to retry.
    @Test func aServerWithoutTheNotificationsListIsUnsupported() async throws {
        // Arrange
        let unit = try await LoaderUnit.make()
        let loader = unit.owner.olderMentionsLoader(sender: NotificationsServer(pages: []), time: unit.unit.environment.time)

        // Act
        let failure: OlderMentionsFailure?
        do {
            _ = try await loader.page(from: nil, trace: .random())
            failure = nil
        } catch {
            failure = error
        }
        await unit.end()

        // Assert
        #expect(failure == .unsupported)
    }

    /// `page` without its commit's version.
    static func counts(_ page: OlderMentionsPage) -> OlderMentionsPage {
        OlderMentionsPage(reported: page.reported, added: page.added, next: page.next)
    }

    /// One notification of `room`: Bob's text mentioning the account at `at`, a reply in `thread` when given. Its event
    /// carries no `room_id`, as Synapse and tuwunel send it, unless `eventRoom` gives one.
    static func notification(_ id: String, in room: RoomId, at: Int64, thread: String? = nil, eventRoom: RoomId? = nil) -> JSONValue {
        var content: JSONValue = ["msgtype": "m.text", "body": "@alice look", "m.mentions": ["user_ids": [.string(LoaderUnit.alice.rawValue)]]]
        if let thread, case .object(var members) = content {
            members = JSONObject(members: members.members + [JSONObject.Member(key: "m.relates_to", value: ["rel_type": "m.thread", "event_id": .string(thread)])])
            content = .object(members)
        }
        var event: JSONValue = [
            "event_id": .string(id), "sender": .string(bob.rawValue), "type": "m.room.message", "origin_server_ts": .number(JSONNumber(at)),
            "content": content,
        ]
        if let eventRoom, case .object(let members) = event {
            event = .object(JSONObject(members: members.members + [JSONObject.Member(key: "room_id", value: eventRoom.jsonValue())]))
        }
        return [
            "actions": ["notify", ["set_tweak": "highlight"]], "event": event, "read": false, "room_id": room.jsonValue(),
            "ts": .number(JSONNumber(at)),
        ]
    }
}

/// An app-role runtime owning Alice's account, joined to the archive with Bob.
private struct LoaderUnit {
    /// Alice.
    static let alice = try! UserId("@alice:fabric.test")

    /// The unit.
    let unit: RuntimeUnit
    /// The process runtime.
    let runtime: ProcessRuntime
    /// The account's lease.
    let owner: AccountRuntime
    /// The runtime's run.
    let running: Task<Void, Never>

    /// A runtime owning a signed-in account joined to the archive.
    static func make() async throws -> LoaderUnit {
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .app, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        let owner = try #require(await runtime.coordinator.runtime(of: account.key))
        try await join(OlderMentionsLoaderTests.archive, owner: account.userId, through: owner)
        return LoaderUnit(unit: unit, runtime: runtime, owner: owner, running: running)
    }

    /// The highlight records, newest first, as `<event> in <thread root or main>`.
    func highlights() async throws -> [String] {
        let page = HistoryPage(limit: try PageLimit(50), after: nil)
        return try await owner.readers.read { snapshot throws(StoreFailure) -> [String] in
            try NotificationHistory.highlights(.every, page: page, in: snapshot).map { record in
                switch record.thread {
                case .main: "\(record.event.rawValue) in main"
                case .thread(let root): "\(record.event.rawValue) in \(root.rawValue)"
                }
            }
        }.value
    }

    /// Projects the same archived records into Activity's Mentions tab.
    func activity() async throws -> ActivityPage {
        let inbox = ActivityInbox(account: owner.account, user: Self.alice, plaintext: DecryptedRelationPlaintext(), vocabulary: unit.environment.vocabulary)
        var mentions = ActivityQuery()
        mentions.types = .mentions
        let query = mentions
        return try await owner.readers.read { snapshot throws(StoreFailure) in try inbox.read(query, in: snapshot) }.value
    }

    /// Quits the runtime.
    func end() async {
        await runtime.quit(.terminating)
        await running.value
    }

    /// Joins `room` with Bob, through the lease's writer.
    private static func join(_ room: RoomId, owner: UserId, through runtime: AccountRuntime) async throws {
        var state = [
            try event(#"{"event_id":"$archive-create","type":"m.room.create","state_key":"","sender":"@bob:fabric.test","origin_server_ts":1700000000000,"content":{"room_version":"11"}}"#, in: room)
        ]
        for (index, user) in [owner, OlderMentionsLoaderTests.bob].enumerated() {
            state.append(
                try event(
                    #"{"event_id":"$archive-member\#(index)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
                    in: room))
        }
        let delta = RoomDelta(
            room: room, section: .join,
            state: .after(StateBlock(events: state), scope: .complete(types: StateTypeSelection(types: .all, members: .complete))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: owner)
        _ = try await runtime.writer.write(.commandImport(TraceID.random()), context: RuntimeUnit.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// An event of `room` decoded from JSON text.
    private static func event(_ json: String, in room: RoomId) throws -> Decoded<TimelineEvent> {
        TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room))
    }
}

/// A homeserver that answers `/notifications` with scripted pages in turn, and 404 `M_UNRECOGNIZED` to everything else
/// and once the pages run out.
private final class NotificationsServer: RequestSender {
    /// The pages still to answer.
    private let pages: Mutex<[JSONValue]>
    /// Each answered request's query items, sorted, as `name=value`.
    private let asked = Mutex<[[String]]>([])

    /// A server answering `pages` in turn.
    init(pages: [JSONValue]) {
        self.pages = Mutex(pages)
    }

    /// Each answered request's query items.
    var queries: [[String]] {
        asked.withLock { $0 }
    }

    /// Answers `/notifications` with the next page.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard E.operation == .getNotifications, let page = pages.withLock({ pages -> JSONValue? in pages.isEmpty ? Optional<JSONValue>.none : .some(pages.removeFirst()) }) else {
            throw .rejected(.unrecognized, status: 404)
        }
        asked.withLock { $0.append(endpoint.query.map { "\($0.name)=\($0.value)" }.sorted()) }
        do throws(ResponseDecodingError) {
            let value = try E.decode(HTTPResponse(status: 200, body: .memory(page.encoded())))
            return Received(value: value, receivedAt: .now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}
