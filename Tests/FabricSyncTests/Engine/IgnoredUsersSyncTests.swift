import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// `m.ignored_user_list` through the sync engine (DC 9.9 "Ignored users", `ignore_users.md`): the room list hides an
/// invite from an ignored inviter, timelines hide an ignored sender's stored events, and unignoring refreshes the state
/// of exactly the rooms shared with the unignored users. Weaker oracle: the responses are scripted as a spec-following
/// server sends them (it withholds an ignored user's events and invites, never their state).
@Suite(.scratchDirectory)
struct IgnoredUsersSyncTests {
    /// The account.
    static let me = LocalEngine.me.rawValue
    /// A user joined to `shared` who also invited the account to `invited`.
    static let bob = "@bob:example.org"
    /// A second user joined to `shared`.
    static let carol = "@carol:example.org"
    /// A user joined only to `quiet`.
    static let dave = "@dave:example.org"
    /// A joined room bob and carol are joined to.
    static let shared = "!shared:example.org"
    /// A joined room neither ignored user is in.
    static let quiet = "!quiet:example.org"
    /// A joined room bob has left.
    static let departed = "!departed:example.org"
    /// The room bob invited the account to.
    static let invited = "!invited:example.org"

    /// Ignoring bob and carol hides bob's invite from the room list and bob's message from `shared`'s timeline, and
    /// queues no refresh; unignoring both shows the invite and the message again, marks `shared`'s account data so its
    /// open timeline reads again, and queues exactly one `sync.refreshRoomState`, for `shared`: none for the room
    /// only dave shares, the room bob left, or the invite. The room bob left is marked too, so its room-list preview is
    /// found again (a message bob sent before leaving may be its newest, DC 10.3), while the room only dave shares is not.
    @Test func unignoringRefreshesOnlySharedRoomsAndIgnoringHidesInviteAndTimeline() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(Self.response("s1", ignored: [], withRooms: true)))
        local.server.answer(since: "s1", with: .body(Self.response("s1", ignored: nil, withRooms: false)))
        try await local.sync { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s1" }
        let listed = try await Self.listedRooms(local)
        let windows = TimelineWindows(reader: RepositoryReader(readers: local.readers, area: .timeline, migrations: .empty))
        let room = try RoomId(Self.shared)

        // Act
        local.server.answer(since: "s1", with: .body(Self.response("s2", ignored: [Self.bob, Self.carol], withRooms: false)))
        local.server.answer(since: "s2", with: .body(Self.response("s2", ignored: nil, withRooms: false)))
        try await local.sync { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s2" }
        let hiddenList = try await Self.listedRooms(local)
        let hiddenSenders = try await Self.senders(windows, room)
        let refreshesWhileIgnored = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(RefreshKeyQuery.all, NoBindings()) }
        let marks = local.feed.subscribe([.accountData])
        local.server.answer(since: "s2", with: .body(Self.response("s3", ignored: [], withRooms: false)))
        local.server.answer(since: "s3", with: .body(Self.response("s3", ignored: nil, withRooms: false)))
        try await local.sync { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s3" }
        let markedRooms = Set(marks.drain().flatMap { $0.changes.scopes(of: .accountData) })
        let restoredList = try await Self.listedRooms(local)
        let restoredSenders = try await Self.senders(windows, room)
        let refreshes = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(RefreshKeyQuery.all, NoBindings()) }

        // Assert
        #expect(listed.contains(try RoomId(Self.invited)))
        #expect(!hiddenList.contains(try RoomId(Self.invited)))
        #expect(hiddenList.contains(room))
        #expect(restoredList.contains(try RoomId(Self.invited)))
        #expect(hiddenSenders == [Self.me])
        #expect(restoredSenders == [Self.bob, Self.me])
        #expect(refreshesWhileIgnored.isEmpty)
        #expect(refreshes.map(\.room) == ["refresh:\(Self.shared)"])
        #expect(markedRooms.contains(.room(room)))
        #expect(!markedRooms.contains(.room(try RoomId(Self.quiet))))
        #expect(markedRooms.contains(.room(try RoomId(Self.departed))))
    }

    /// A response with next batch `next`, an `m.ignored_user_list` listing `ignored` (none when `nil`) and, when
    /// `withRooms`, the four rooms as an initial sync delivers them.
    private static func response(_ next: String, ignored: [String]?, withRooms: Bool) -> [UInt8] {
        let accountData: [String] = ignored.map { users -> [String] in
            let members = users.map { #""\#($0)":{}"# }.joined(separator: ",")
            return [#"{"type":"m.ignored_user_list","content":{"ignored_users":{\#(members)}}}"#]
        } ?? []
        guard withRooms else {
            return SyntheticSync.response(nextBatch: next, accountData: accountData)
        }
        let joined = [
            joinedRoom(shared, joined: [bob, carol], left: [], timeline: [SyntheticSync.message("$from_bob", sender: bob, body: "hi")]),
            joinedRoom(quiet, joined: [dave], left: [], timeline: []),
            joinedRoom(departed, joined: [], left: [bob], timeline: []),
        ]
        let invite =
            #""\#(invited)":{"invite_state":{"events":[{"type":"m.room.member","state_key":"\#(me)","sender":"\#(bob)","content":{"membership":"invite"}}]}}"#
        var body = String(decoding: SyntheticSync.response(nextBatch: next, joined: joined, accountData: accountData), as: UTF8.self)
        body.removeLast(2)
        body += #","invite":{\#(invite)}}}"#
        return Array(body.utf8)
    }

    /// A joined room created by the account, with the members of `joined` and `left` and the account's own message
    /// after `timeline`.
    private static func joinedRoom(_ room: String, joined: [String], left: [String], timeline: [String]) -> String {
        let tag = room.dropFirst().prefix { $0 != ":" }
        let memberEvents = joined.map { member($0, "join", tag: tag) } + left.map { member($0, "leave", tag: tag) }
        return SyntheticSync.room(
            room, state: SyntheticSync.baseState(room: room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: room, user: me)] + memberEvents,
            timeline: timeline + [SyntheticSync.message("$own_\(tag)", sender: me, body: "mine", ts: 3_000)])
    }

    /// The member event of `user` with `membership` in the room tagged `tag`.
    private static func member(_ user: String, _ membership: String, tag: Substring) -> String {
        SyntheticSync.state(
            "$member_\(tag)_\(user.dropFirst().prefix { $0 != ":" })", type: "m.room.member", key: user, sender: user,
            content: #"{"membership":"\#(membership)"}"#)
    }

    /// The rooms of the room list's first page.
    private static func listedRooms(_ local: LocalEngine) async throws -> [RoomId] {
        let pages = RoomListPages(reader: RepositoryReader(readers: local.readers, area: .roomList, migrations: .empty))
        return try await pages.firstPage(limit: try PageLimit(500)).value.items.map(\.room)
    }

    /// The distinct senders of the message rows of `room`'s latest window, sorted.
    private static func senders(_ windows: TimelineWindows, _ room: RoomId) async throws -> [String] {
        guard case .window(let window) = try await windows.window(room: room, .latest(try WindowRows(TimelineWindow.maximumRows))).value else {
            return []
        }
        let messages = window.items.compactMap { row -> String? in
            guard case .event(let event) = row.content, event.type.rawValue == "m.room.message" else {
                return nil
            }
            return event.sender.rawValue
        }
        return Set(messages).sorted()
    }
}

/// The natural keys (`refresh:<room>`) of the `sync.refreshRoomState` intents.
private enum RefreshKeyQuery: StoreQuery {
    /// Every refresh, oldest first.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One key.
    typealias Row = RefreshKey

    /// The SQL.
    var sql: StaticString { "SELECT idempotency_key FROM intent WHERE kind = 'sync.refreshRoomState' ORDER BY created_commit, rowid" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// One refresh intent's natural key.
private struct RefreshKey: SQLRowDecodable, Sendable {
    /// The text after the kind and its zero separator.
    let room: String

    /// Decodes the idempotency key bytes.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let bytes = try row.blob(0)
        room = String(decoding: bytes.drop { $0 != 0 }.dropFirst(), as: UTF8.self)
    }
}

