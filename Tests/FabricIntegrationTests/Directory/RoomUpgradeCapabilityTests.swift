import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricWork
import Foundation
import Testing

/// Room upgrades and the server names of joins and knocks through the app's production composition against tuwunel
/// (DC 9.8 and 12.1, CR-W14-43; `room_upgrades.md` lines 11 to 23, `room_upgrades.yaml` `additional_creators`,
/// `joining.yaml` and `knocking.yaml` `via` from v1.12; the A31 repairs R039 and R057, the A32 repairs R040 and R085,
/// and N05 of CR-W14-24). Every backend is the one `AccountSurface` hands the window (`upgrades`, `admin.upgrader`,
/// `forms`); the proxy's log is what the server was sent, and the server's own state is read back as another user.
///
/// A server advertising nothing from v1.12 is tuwunel behind a proxy that answers `/versions` with `["v1.11"]` from
/// the app's first request, so the sign-in records it; otherwise the app records tuwunel's own versions.
///
/// Nothing waits on a clock: each wait is for a commit after which the store holds what the step needs and keeps
/// holding (`CommitWait`), or for the backend's own answer, which ends with the commit that made it; the directory
/// backend's bound on following a join runs on a clock the tests never move.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomUpgradeCapabilityTests {
    /// One server's advertised versions as the app sees them, and the query parameter name a join's or knock's servers
    /// must travel under.
    struct RoutingCase: Sendable, CustomTestStringConvertible {
        /// The proxy's rules that shape `/versions`; none for tuwunel's own answer.
        let rules: [ScenarioProxyRule]
        /// The query parameter name.
        let parameter: String
        /// The case's name in the test report.
        let testDescription: String
    }

    /// tuwunel's own versions (which include v1.12 and later) get `via`; `/versions` answered `["v1.11"]` gets
    /// `server_name`.
    nonisolated static let routingCases = [
        RoutingCase(rules: [], parameter: "via", testDescription: "tuwunel's own versions"),
        RoutingCase(
            rules: [
                ScenarioProxyRule(
                    match: .exactPath("/_matrix/client/versions", method: .get),
                    fault: .replace(ReplacementResponse(status: 200, body: .json(["versions": ["v1.11"]])), forward: .never))
            ],
            parameter: "server_name", testDescription: "versions rewritten to v1.11"),
    ]

    /// Bob and Alice share Bob's room, which Alice has marked a favourite, and Bob upgrades it. Alice's Go to New Room
    /// joins the successor once, through the tombstone sender's (Bob's) server under the name her server's versions
    /// call for, and the settings' migration then carries her favourite as an edit of the successor's tags. Asked
    /// again once she is joined, it opens the successor and sends nothing. From the successor, Go to Earlier Room
    /// opens the old room, which she never left, at the place the create event's predecessor names, without a request.
    ///
    /// The edit's first request, the read of the successor's tags, is held at the proxy, so the edit's intent stays in
    /// the store until the test releases it: whether the migration has already finished when the test looks does not
    /// change what it finds. tuwunel copies a joining user's tags from the predecessor itself, so the successor's tags
    /// in the store say nothing about the migration; its edit does. The join is recorded before the sync that brings
    /// the successor's state, so Go to Earlier Room is asked once the store holds the successor's `m.room.create`.
    @Test(arguments: routingCases)
    func goToNewRoomFollowsBobsUpgradeAndLeadsBack(_ routing: RoutingCase) async throws {
        try await AppSurfaceScenario.with(user: "alice", rules: routing.rules) { scenario in
            // Arrange
            let alice = scenario.user.userID
            let bob = try await scenario.server.registerUser(prefix: "bob")
            let old = try await PublishedRooms.create(["preset": "public_chat", "room_version": "11", "name": "Plans"], by: bob, in: scenario)
            try await UpgradeSteps.join(old, as: scenario.user, in: scenario)
            try await UpgradeSteps.favourite(old, as: scenario.user, in: scenario)
            let successor = try await UpgradeSteps.upgrade(old, to: "11", as: bob, in: scenario)
            let tombstone = try await UpgradeSteps.tombstone(of: old, readBy: bob, in: scenario)
            let expectedTarget = try await UpgradeSteps.predecessorTarget(of: successor, tombstone: tombstone, readBy: bob, in: scenario)
            try await UpgradeSteps.untilStored(scenario, "the tombstone and the favourite of the old room") { snapshot throws(StoreFailure) in
                let links = try RoomUpgradeLinks.read(old, account: alice, in: snapshot)
                let favourite = try UpgradeSteps.isFavourite(old, in: snapshot)
                return links.successor != nil && favourite ? true : nil
            }
            let upgrades = scenario.surface.upgrades
            try await scenario.proxy.addRule(UpgradeSteps.tagsRead(of: successor), .hold(name: UpgradeSteps.tagsHold, until: .release))
            let mark = try await scenario.proxy.logMark()

            // Act
            let first = await upgrades.goToSuccessor(from: old, access: .member, mayJoin: true)
            let carried = try await UpgradeSteps.favouriteEditQueued(for: successor, after: first, in: scenario)
            try await scenario.proxy.release(name: UpgradeSteps.tagsHold)
            let joins = try await UpgradeSteps.joinQueries(since: mark, in: scenario)
            try await UpgradeSteps.untilStored(scenario, "the successor's create event") { snapshot throws(StoreFailure) in
                try UpgradeSteps.holdsCreate(of: successor, in: snapshot) ? true : nil
            }
            let secondMark = try await scenario.proxy.logMark()
            let second = await upgrades.goToSuccessor(from: old, access: .member, mayJoin: true)
            let back = await upgrades.goToPredecessor(from: successor, access: .member, mayJoin: true)
            let later = try await UpgradeSteps.joinQueries(since: secondMark, in: scenario)

            // Assert
            #expect(first == .joined(.successor(successor)))
            #expect(carried)
            #expect(joins == [[routing.parameter: bob.userID.server.rawValue]])
            #expect(second == .open(.successor(successor)))
            #expect(back == .open(.predecessor(old, at: expectedTarget)))
            #expect(later.isEmpty)
        }
    }

    /// Bob publishes a public room and a knock room. Alice joins the first and knocks on the second through the
    /// directory backend, naming Bob's server: each request carries that server once, under the name her server's
    /// versions call for, and never under the other.
    @Test(arguments: routingCases)
    func directoryJoinAndKnockSendTheServerUnderTheAdvertisedName(_ routing: RoutingCase) async throws {
        try await AppSurfaceScenario.with(user: "alice", rules: routing.rules) { scenario in
            // Arrange
            let bob = try await scenario.server.registerUser(prefix: "bob")
            let open = try await PublishedRooms.publish(name: "Open Hall", rule: ["join_rule": "public"], by: bob, in: scenario)
            let knock = try await PublishedRooms.publish(name: "Knock Club", rule: ["join_rule": "knock"], by: bob, in: scenario)
            let directory = scenario.surface.forms.timingJoins(on: TestClock()).rooms(access: .member)
            let openRow = try await PublishedRooms.row(of: open, in: directory)
            let knockRow = try await PublishedRooms.row(of: knock, in: directory)
            let server = bob.userID.server
            let mark = try await scenario.proxy.logMark()

            // Act
            let joined = await directory.join(openRow, as: .join, via: server, reason: .none)
            let knocked = await directory.join(knockRow, as: .knock, via: server, reason: .none)
            let sent = try await scenario.proxy.log(since: mark).filter { $0.method == "POST" && ($0.path.contains("/join/") || $0.path.contains("/knock/")) }

            // Assert
            #expect(joined == .joined)
            #expect(knocked == .knocked)
            #expect(sent.map { $0.path.contains("/knock/") ? "knock" : "join" } == ["join", "knock"])
            #expect(sent.map(\.query) == [[routing.parameter: server.rawValue], [routing.parameter: server.rawValue]])
        }
    }

    /// Alice upgrades her version 11 room to version 12 through Room Settings' backend, choosing Bob as a co-creator:
    /// the server's successor is version 12 and lists Bob in its `m.room.create` `additional_creators` with the old
    /// room as its predecessor, and the old room's tombstone names it.
    @Test func upgradeFromRoomSettingsBackendKeepsTheCoCreatorOnTuwunel() async throws {
        try await AppSurfaceScenario.with(user: "alice") { scenario in
            // Arrange
            let bob = try await scenario.server.registerUser(prefix: "bob")
            let old = try await PublishedRooms.create(["preset": "private_chat", "room_version": "11", "name": "Plans"], by: scenario.user, in: scenario)
            let upgrader = scenario.surface.admin.upgrader
            let plan = try await UpgradeSteps.plan(of: old, offering: .known(.v12), by: upgrader, in: scenario)

            // Act
            let outcome = await upgrader.upgrade(plan, to: .version(.known(.v12)), creators: .chosen([bob.userID]))
            let tombstone = try await UpgradeSteps.state("m.room.tombstone", of: old, readBy: scenario.user, in: scenario)
            let successor = try await UpgradeSteps.successor(of: tombstone)
            let create = try await UpgradeSteps.state("m.room.create", of: successor, readBy: scenario.user, in: scenario)

            // Assert
            #expect(outcome == .upgraded(successor))
            #expect(create["room_version"] == "12")
            #expect(create["additional_creators"] == [.string(bob.userID.rawValue)])
            #expect(UpgradeSteps.member("room_id", of: create["predecessor"]) == .string(old.rawValue))
        }
    }
}

/// The server steps and store reads of the room upgrade capability tests.
@MainActor
enum UpgradeSteps {
    /// Joins `room` as `user` on the server directly, not through the app.
    static func join(_ room: RoomId, as user: TestAccount, in scenario: AppSurfaceScenario) async throws {
        _ = try await scenario.server.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(PublishedRooms.encoded(room.rawValue))", body: [:]), as: user)
            .requiring(status: 200..<300, path: "join")
    }

    /// Tags `room` `m.favourite` for `user` on the server directly.
    static func favourite(_ room: RoomId, as user: TestAccount, in scenario: AppSurfaceScenario) async throws {
        let path = "/_matrix/client/v3/user/\(PublishedRooms.encoded(user.userID.rawValue))/rooms/\(PublishedRooms.encoded(room.rawValue))/tags/m.favourite"
        _ = try await scenario.server.request(RawAdminRequest(method: .put, path: path, body: ["order": .number(try JSONNumber("0.5"))]), as: user)
            .requiring(status: 200..<300, path: "tags")
    }

    /// Upgrades `room` to `version` as `user` on the server directly; the replacement room.
    static func upgrade(_ room: RoomId, to version: String, as user: TestAccount, in scenario: AppSurfaceScenario) async throws -> RoomId {
        let path = "/_matrix/client/v3/rooms/\(PublishedRooms.encoded(room.rawValue))/upgrade"
        let text = try await scenario.server.request(RawAdminRequest(method: .post, path: path, body: ["new_version": .string(version)]), as: user)
            .requiring(status: 200..<300, path: "upgrade").document().root.decode(String.self, at: "replacement_room")
        return try RoomId(text)
    }

    /// The event ID of `room`'s `m.room.tombstone`, the newest tombstone of its timeline as `reader` pages it back.
    static func tombstone(of room: RoomId, readBy reader: TestAccount, in scenario: AppSurfaceScenario) async throws -> EventId {
        let path = "/_matrix/client/v3/rooms/\(PublishedRooms.encoded(room.rawValue))/messages"
        let query = ["dir": "b", "limit": "1", "filter": #"{"types":["m.room.tombstone"]}"#]
        let root = try await scenario.server.request(RawAdminRequest(method: .get, path: path, query: query), as: reader)
            .requiring(status: 200..<300, path: "messages").document().root
        guard let first = try root.member("chunk").elements().first else {
            throw UpgradeStepsError.noTombstone(room)
        }
        return try EventId(try first.decode(String.self, at: "event_id"))
    }

    /// Where Go to Earlier Room must open `successor`'s predecessor, by `m.room.create`'s rule: the create event's
    /// `predecessor.event_id` when the server set it, otherwise the old room's tombstone `tombstone`.
    static func predecessorTarget(of successor: RoomId, tombstone: EventId, readBy reader: TestAccount, in scenario: AppSurfaceScenario) async throws
        -> PredecessorTarget
    {
        let create = try await state("m.room.create", of: successor, readBy: reader, in: scenario)
        guard case .string(let text)? = member("event_id", of: create["predecessor"]) else {
            return .tombstone(tombstone)
        }
        return .event(try EventId(text))
    }

    /// The content of `room`'s state event of `type` with an empty state key, as `reader` reads it from the server.
    static func state(_ type: String, of room: RoomId, readBy reader: TestAccount, in scenario: AppSurfaceScenario) async throws -> JSONObject {
        let path = "/_matrix/client/v3/rooms/\(PublishedRooms.encoded(room.rawValue))/state/\(type)/"
        let root = try await scenario.server.request(RawAdminRequest(method: .get, path: path), as: reader)
            .requiring(status: 200..<300, path: type).document().root
        guard case .object(let content) = try root.value() else {
            throw UpgradeStepsError.notAnObject(type)
        }
        return content
    }

    /// The replacement room a tombstone's content names.
    static func successor(of tombstone: JSONObject) async throws -> RoomId {
        guard case .string(let text)? = tombstone["replacement_room"] else {
            throw UpgradeStepsError.noReplacement
        }
        return try RoomId(text)
    }

    /// The member `key` of `value` when it is an object.
    nonisolated static func member(_ key: JSONKey, of value: JSONValue?) -> JSONValue? {
        guard case .object(let object)? = value else {
            return nil
        }
        return object[key]
    }

    /// The queries of the joins (`POST /join/{roomIdOrAlias}`) the server was sent since log position `mark`, in order.
    static func joinQueries(since mark: Int, in scenario: AppSurfaceScenario) async throws -> [[String: String]] {
        try await scenario.proxy.log(since: mark).filter { $0.method == "POST" && $0.path.contains("/join/") }.map(\.query)
    }

    /// The upgrade plan of `room` once the store holds the room's version and the server's room versions, which list
    /// `version`.
    static func plan(of room: RoomId, offering version: RoomVersion, by upgrader: RoomUpgrader, in scenario: AppSurfaceScenario) async throws
        -> RoomUpgradePlan
    {
        let found = await CommitWait.until(feed: scenario.surface.feed) { () async -> RoomUpgradePlan? in
            guard case .plan(let plan) = await upgrader.plan(of: room), plan.versions.lists(version) else {
                return nil
            }
            return plan
        }
        guard let found else {
            throw UpgradeStepsError.stoppedWaiting("the upgrade plan")
        }
        return found
    }

    /// Returns once `read` finds a value in the scenario's store, read now and after each of its commits.
    static func untilStored(
        _ scenario: AppSurfaceScenario, _ what: String, _ read: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool?
    ) async throws {
        let readers = scenario.surface.readers
        guard await CommitWait.until(feed: scenario.surface.feed, { () async -> Bool? in try? await readers.read(read).value }) != nil else {
            throw UpgradeStepsError.stoppedWaiting(what)
        }
    }

    /// The name of the proxy's hold of the settings migration's read of the successor's tags.
    static let tagsHold = "successor-tags"

    /// The proxy match of the read of `room`'s tags (`GET /user/{userId}/rooms/{roomId}/tags`, encoded or not): the
    /// first request of a shared-document edit of them, and no other part of the app reads them.
    nonisolated static func tagsRead(of room: RoomId) -> ProxyMatch {
        let local = String(room.rawValue.dropFirst().prefix { $0 != ":" })
        return ProxyMatch(method: .get, path: "^/_matrix/client/v3/user/[^/]+/rooms/[^/]*\(NSRegularExpression.escapedPattern(for: local))[^/]*/tags$")
    }

    /// Whether Go to New Room's settings migration queued the old room's favourite as an edit of `successor`'s tags,
    /// while the proxy holds that edit's read of the tags (`tagsRead(of:)`), so the edit stays in the store.
    ///
    /// False at once when the navigation `outcome` did not join `successor`, or when the store holds neither the
    /// migration (`sync.migrateRoomSettings`, submitted before Go to New Room answers) nor the edit it queues in the
    /// commit that ends it, so a missing migration fails instead of waiting. The migration is only submitted to the
    /// inbox by then; the importer, which imports in arrival order, may not have imported it yet, so the read waits
    /// first for a room-opening command submitted after it to be recorded. The two hold one after the other without
    /// a gap, whichever the test reads, because the held edit cannot end. Otherwise it waits for the commit after which
    /// the migration is gone and answers whether its edit of the successor's tags is there.
    static func favouriteEditQueued(for successor: RoomId, after outcome: UpgradeNavigation, in scenario: AppSurfaceScenario) async throws -> Bool {
        let readers = scenario.surface.readers
        let lane = LaneKey.sharedDocument(.roomTags(successor)).encoded
        _ = try await scenario.surface.commands.submit(try Command(RoomOpenedCommand(room: successor), lane: .independent, origin: .ui))
        let imported = await CommitWait.until(feed: scenario.surface.feed) { () async -> Bool? in
            let opened = try? await readers.read { snapshot throws(StoreFailure) in
                try snapshot.query(RoomOpenedProbe.ofRoom, successor.rawValue).first
            }.value
            return opened == nil ? nil : true
        }
        guard imported != nil else {
            throw UpgradeStepsError.stoppedWaiting("the import of the commands Go to New Room submitted")
        }
        let read: @Sendable () async -> MigrationTrace? = {
            try? await readers.read { snapshot throws(StoreFailure) in
                MigrationTrace(
                    migrating: try snapshot.query(IntentKindsProbe.all, NoBindings()).contains(MigrateRoomSettingsKind.id.rawValue),
                    tagEdits: try snapshot.query(IntentLanesOfKindProbe.byKind, SharedDocumentEditKind<UserDocuments>.id.rawValue).filter { $0 == lane }.count)
            }.value
        }
        guard outcome == .joined(.successor(successor)), let now = await read(), now.migrating || now.tagEdits > 0 else {
            return false
        }
        let ended = await CommitWait.until(feed: scenario.surface.feed) { () async -> MigrationTrace? in
            guard let trace = await read(), !trace.migrating else {
                return nil
            }
            return trace
        }
        guard let ended else {
            throw UpgradeStepsError.stoppedWaiting("the end of the settings migration")
        }
        return ended.tagEdits == 1
    }

    /// Whether the store holds an `m.room.create` of `room`, valid or not: what sync stored, read without the links
    /// Go to Earlier Room derives from it.
    nonisolated static func holdsCreate(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return false
        }
        return try !snapshot.query(RoomStateTypeProbe.byKey, Parameters(nid, "m.room.create")).isEmpty
    }

    /// Whether the store's `m.tag` of `room` holds `m.favourite`.
    nonisolated static func isFavourite(_ room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try snapshot.lookup(room), let bytes = try snapshot.query(RoomTagsProbe.content, Parameters(nid, "m.tag")).first,
            let content = try? TagContent(json: JSONDocument.parse(bytes).root)
        else {
            return false
        }
        return (content.tags ?? []).contains { $0.name == .favourite }
    }
}

/// A room's account-data document of one type.
private enum RoomTagsProbe: StoreQuery {
    /// By room and type.
    case content

    /// The room and the type.
    typealias Bindings = Parameters<RoomNid, String>
    /// The content bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 2 AND room_nid = ? AND type = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's state key `""` of one type.
private enum RoomStateTypeProbe: StoreQuery {
    /// By room and type.
    case byKey

    /// The room and the type.
    typealias Bindings = Parameters<RoomNid, String>
    /// The type.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT type FROM room_state WHERE room_nid = ? AND type = ? AND state_key = ''" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// What the store holds of a settings migration: whether its intent is still there, and how many shared-document
/// edits of the successor's tags it holds.
private struct MigrationTrace: Sendable {
    /// The migration's intent is in the store.
    let migrating: Bool
    /// The edits of the successor's tags in the store.
    let tagEdits: Int
}

/// The lanes of the store's intents of one kind.
private enum IntentLanesOfKindProbe: StoreQuery {
    /// By kind.
    case byKind

    /// The kind.
    typealias Bindings = String
    /// The lane's stored text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT lane FROM intent WHERE kind = ? AND lane IS NOT NULL ORDER BY created_commit" }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}

/// Whether the store recorded an opening of a room (`room_opened`, DC 16).
private enum RoomOpenedProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The room's integer.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT o.room_nid FROM room_opened AS o JOIN room_ref AS r ON r.room_nid = o.room_nid WHERE r.room_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The kinds of the store's intents.
private enum IntentKindsProbe: StoreQuery {
    /// Every intent.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The kind.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT kind FROM intent ORDER BY created_commit" }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}

/// Why an upgrade step could not be taken.
enum UpgradeStepsError: Error {
    /// A state read answered something other than an object.
    case notAnObject(String)
    /// The tombstone names no replacement room.
    case noReplacement
    /// The room's timeline holds no tombstone.
    case noTombstone(RoomId)
    /// The wait ended (its task cancelled or the feed closed) before it found what it waited for.
    case stoppedWaiting(String)
}
