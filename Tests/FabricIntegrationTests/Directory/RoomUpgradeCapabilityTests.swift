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

/// Upgrade rooms against Tuwunel and verify the successor, routing and state visible to another account.
///
/// A server advertising nothing from v1.12 is tuwunel behind a proxy that answers `/versions` with `["v1.11"]` from
/// the app's first request, so the sign-in records it; otherwise the app records tuwunel's own versions.
///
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

            #expect(first == .joined(.successor(successor)))
            #expect(carried)
            #expect(joins == [[routing.parameter: bob.userID.server.rawValue]])
            #expect(second == .open(.successor(successor)))
            #expect(back == .open(.predecessor(old, at: expectedTarget)))
            #expect(later.isEmpty)
        }
    }

    /// Alice upgrades her version 11 room to version 12 through Room Settings' backend, choosing Bob as a co-creator:
    /// the server's successor is version 12 and lists Bob in its `m.room.create` `additional_creators` with the old
    /// room as its predecessor, and the old room's tombstone names it.
    @Test func upgradeFromRoomSettingsBackendKeepsTheCoCreatorOnTuwunel() async throws {
        try await AppSurfaceScenario.with(user: "alice") { scenario in
            let bob = try await scenario.server.registerUser(prefix: "bob")
            let old = try await PublishedRooms.create(["preset": "private_chat", "room_version": "11", "name": "Plans"], by: scenario.user, in: scenario)
            let upgrader = scenario.surface.admin.upgrader
            let plan = try await UpgradeSteps.plan(of: old, offering: .known(.v12), by: upgrader, in: scenario)

            let outcome = await upgrader.upgrade(plan, to: .version(.known(.v12)), creators: .chosen([bob.userID]))
            let tombstone = try await UpgradeSteps.state("m.room.tombstone", of: old, readBy: scenario.user, in: scenario)
            let successor = try await UpgradeSteps.successor(of: tombstone)
            let create = try await UpgradeSteps.state("m.room.create", of: successor, readBy: scenario.user, in: scenario)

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
                try snapshot.query(roomOpenedProbe, successor.rawValue).first
            }.value
            return opened == nil ? nil : true
        }
        guard imported != nil else {
            throw UpgradeStepsError.stoppedWaiting("the import of the commands Go to New Room submitted")
        }
        let read: @Sendable () async -> MigrationTrace? = {
            try? await readers.read { snapshot throws(StoreFailure) in
                MigrationTrace(
                    migrating: try snapshot.query(intentKindsProbe, NoBindings()).contains(MigrateRoomSettingsKind.id.rawValue),
                    tagEdits: try snapshot.query(intentLanesOfKindProbe, SharedDocumentEditKind<UserDocuments>.id.rawValue).filter { $0 == lane }.count)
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
        return try !snapshot.query(roomStateTypeProbe, Parameters(nid, "m.room.create")).isEmpty
    }

    /// Whether the store's `m.tag` of `room` holds `m.favourite`.
    nonisolated static func isFavourite(_ room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try snapshot.lookup(room), let bytes = try snapshot.query(roomTagsProbe, Parameters(nid, "m.tag")).first,
            let content = try? TagContent(json: JSONDocument.parse(bytes).root)
        else {
            return false
        }
        return (content.tags ?? []).contains { $0.name == .favourite }
    }
}

/// A room's account-data document of one type.
/// Binds the room and the type.
private let roomTagsProbe: some StoreQuery<Parameters<RoomNid, String>, [UInt8]> = SyncModule.query(
    "SELECT content FROM account_data WHERE scope = 2 AND room_nid = ? AND type = ?"
)

/// A room's state key `""` of one type.
/// Binds the room and the type.
private let roomStateTypeProbe: some StoreQuery<Parameters<RoomNid, String>, String> = SyncModule.query(
    "SELECT type FROM room_state WHERE room_nid = ? AND type = ? AND state_key = ''"
)

/// What the store holds of a settings migration: whether its intent is still there, and how many shared-document
/// edits of the successor's tags it holds.
private struct MigrationTrace: Sendable {
    /// The migration's intent is in the store.
    let migrating: Bool
    /// The edits of the successor's tags in the store.
    let tagEdits: Int
}

/// The lanes of the store's intents of one kind.
/// Binds the kind.
private let intentLanesOfKindProbe: some StoreQuery<String, String> = WorkModule.query(
    "SELECT lane FROM intent WHERE kind = ? AND lane IS NOT NULL ORDER BY created_commit"
)

/// The kinds of the store's intents.
/// Every intent.
private let intentKindsProbe: some StoreQuery<NoBindings, String> = WorkModule.query("SELECT kind FROM intent ORDER BY created_commit")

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
