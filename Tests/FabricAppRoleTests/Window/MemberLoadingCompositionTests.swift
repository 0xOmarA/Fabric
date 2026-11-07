import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Testing

/// A lazily loaded room's whole member list through the production composition (DC 9.3 "fetch on open"; spec
/// "Lazy-loading room members"; R169): an unencrypted room the user only reads, where Bob, Carol and Dave are members
/// and only Bob has spoken, so the store holds the member events of the user, Alice and Bob. Opening View › Members, or
/// starting a mention in its composer, submits `sync.loadMembers`; the owner reads `GET /members` once and the list
/// becomes complete with Carol and Dave. Before, it stayed labelled "Loading all members" for good.
///
/// No wait has a clock, and every wait ends whatever the outcome: a room read other than the scripted `/members` is
/// refused at once, so a loading that asks the wrong room or path fails rather than retrying. Each test first waits for
/// the window's ask to be recorded or not made (the member list's or the autocomplete's own tasks returning). It then
/// submits a barrier behind it, a storage-settings command the owner applies at import, so once the store holds the
/// barrier's budget the ask has been imported too. The scene's wait at the account's commits (`committed(feed:_:)`)
/// ends when the list is complete, or when the barrier is in and no `sync.loadMembers` intent is live: nothing more will
/// load (a window that never asked, an import that queued nothing, a loading that ended without the list). It fails
/// once the scene comes to rest with neither (a barrier or an ask never imported). The member list is then asked to
/// read again, and frames run until it shows a read at or after the version that ended the wait.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MemberLoadingCompositionTests {
    /// The lazily loaded room.
    nonisolated static let room = try! RoomId("!crowd:fabric.test")
    /// The path of its `/members`.
    nonisolated static let membersPath = "/_matrix/client/v3/rooms/!crowd:fabric.test/members"
    /// Every other room read: refused at once as unknown to the server, so a loading that asks anything but the room's
    /// `/members` ends failed instead of retrying a missing connection on the system clocks, and the wait still ends.
    nonisolated static let roomReadsPrefix = "/_matrix/client/v3/rooms/"
    /// Bob, who spoke.
    nonisolated static let bob = try! UserId("@bob:fabric.test")
    /// Carol and Dave, who never spoke.
    nonisolated static let silent = [try! UserId("@carol:fabric.test"), try! UserId("@dave:fabric.test")]
    /// The storage budget the barrier sets, which nothing else in the scene sets.
    nonisolated static let barrierBudget: Int64 = 5_123_456_789

    /// View › Members on the lazily loaded room sends one `GET /members`, and the list then shows all five members and
    /// is no longer labelled partial.
    @Test func openingAPartialMemberListLoadsAllMembers() async throws {
        // Arrange
        let open = try await Self.launch()
        await open.waitUntilOwned()
        await open.openRoom(Self.room)
        let before = try await Self.coverage(in: open)

        // Act
        open.window.perform(.members)
        let members = open.window.inspector.shown as? MemberListViewController
        await open.scene.settle { members == nil || members?.displayed.isEmpty == false }
        let firstShown = members?.displayed.count
        let firstStatus = members?.statusText
        let model = members?.shownModel
        await open.scene.settle { (model?.runningTasks ?? 0) == 0 }
        let end = try await Self.loadingEnd(in: open)
        model?.refresh()
        await open.scene.settle { model.map { Self.shows(end.version, $0.shownVersion) } ?? true }
        let shown = Set(members?.displayed.map(\.id) ?? [])
        let status = members?.statusText
        let requests = open.scene.transport.count(.get, Self.membersPath)
        await open.close()

        // Assert
        #expect(model != nil)
        #expect(before == .partial)
        #expect(firstShown == 3)
        #expect(firstStatus != nil)
        #expect(end.coverage == .complete)
        #expect(shown == Set([AppScene.me, AppScene.alice, Self.bob] + Self.silent))
        #expect(status == nil)
        #expect(requests == 1)
    }

    /// Typing "@Da" in the lazily loaded room's composer starts a mention completion, which sends one `GET /members`; the
    /// store then holds Dave, who never spoke, and the list is complete.
    @Test func mentionCompletionInAPartialRoomLoadsAllMembers() async throws {
        // Arrange
        let open = try await Self.launch()
        await open.waitUntilOwned()
        await open.openRoom(Self.room)
        guard case .room(_, _, let composer) = open.session.shown else {
            Issue.record("the room is not shown")
            await open.close()
            return
        }

        // Act
        composer.textView.insertText("@Da", replacementRange: NSRange(location: NSNotFound, length: 0))
        await open.scene.settled { await composer.autocompleteSettled() }
        let end = try await Self.loadingEnd(in: open)
        let dave = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try snapshot.query(MemberRowProbe.membership, FabricStore.Parameters(Self.room.rawValue, "@dave:fabric.test")).first
        }
        let requests = open.scene.transport.count(.get, Self.membersPath)
        await open.close()

        // Assert
        #expect(end.coverage == .complete)
        #expect(dave == FabricStore.Membership.join.rawValue)
        #expect(requests == 1)
    }

    /// Launches over the lazily loaded room, with Bob's message in it, and scripts its `/members` answer; every other room
    /// read is refused (`M_UNRECOGNIZED`), since the transport would otherwise fail it as not connected and the
    /// loading would stay live, retrying, so the wait would never end.
    static func launch() async throws -> OpenWindow {
        try await OpenWindow.launch(rooms: 0) { scene, account in
            try await scene.join([SceneRoom(room: room, name: "Crowd", others: [bob], members: .lazy)], in: account.key)
            try await scene.sync([.text("$bob-spoke:fabric.test", in: room, body: "hello", at: 1_700_000_100_000)], in: account.key)
            let everyone = [AppScene.me, AppScene.alice, bob] + silent
            let events = everyone.enumerated().map { index, user in
                #"{"event_id":"$crowd-all-\#(index)","room_id":"\#(room.rawValue)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#
            }
            scene.transport.answer(.get, membersPath, status: 200, body: #"{"chunk":[\#(events.joined(separator: ","))]}"#)
            scene.transport.answer(.get, pathPrefix: roomReadsPrefix, status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#)
        }
    }

    /// The room's member coverage in the store.
    static func coverage(in open: OpenWindow) async throws -> MemberCoverage? {
        let code = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try snapshot.query(CoverageProbe.ofRoom, room.rawValue).first
        }
        return code.flatMap(MemberCoverage.init(rawValue:))
    }

    /// Submits the barrier behind the window's ask, then returns at the first read, now, at a commit of the account's
    /// feed or at rest (`AppScene.committed(feed:_:)`), that finds the list complete, or the barrier imported and no
    /// `sync.loadMembers` intent live. When the scene comes to rest with neither, the wait has recorded its issue and
    /// this throws `MemberLoadingWaitError.sceneRested`.
    static func loadingEnd(in open: OpenWindow, sourceLocation: SourceLocation = #_sourceLocation) async throws -> LoadingEnd {
        let barrier = StorageSettings(budget: try StoreBytes(barrierBudget), encryptedHistory: .evictable)
        _ = try await open.session.surface.commands.submit(try Command(SetStorageSettingsCommand(settings: barrier), lane: .independent, origin: .ui))
        let scene = open.scene
        let account = open.account.key
        let end = await scene.committed(feed: open.session.surface.feed, sourceLocation: sourceLocation) { () async -> LoadingEnd? in
            let reading = try? await scene.read(account) { snapshot throws(StoreFailure) in
                LoadingReading(
                    coverage: try snapshot.query(CoverageProbe.ofRoom, room.rawValue).first.flatMap(MemberCoverage.init(rawValue:)),
                    barrierIn: try snapshot.query(LoadingProbe.budget, NoBindings()).first == barrierBudget,
                    liveLoadings: try snapshot.query(LoadingProbe.liveLoadings, NoBindings()).first ?? 0, version: snapshot.version)
            }
            return reading.flatMap(\.end)
        }
        guard let end else {
            throw MemberLoadingWaitError.sceneRested
        }
        return end
    }

    /// Whether a list read at `shown` shows the commit at `version`.
    static func shows(_ version: StoreVersion, _ shown: ShownVersion) -> Bool {
        guard case .read(let read) = shown else {
            return false
        }
        return read >= version
    }
}

/// How the wait for a member loading ended: the coverage the store then held, and the version it was read at.
struct LoadingEnd: Sendable {
    /// The room's member coverage.
    let coverage: MemberCoverage?
    /// The store version of the read.
    let version: StoreVersion
}

/// One read of the loading's progress.
private struct LoadingReading: Sendable {
    /// The room's member coverage.
    let coverage: MemberCoverage?
    /// Whether the barrier's budget is in the store.
    let barrierIn: Bool
    /// The live `sync.loadMembers` intents.
    let liveLoadings: Int64
    /// The store version of the read.
    let version: StoreVersion

    /// The end, when this read shows one: a complete list, or the barrier in with no loading live.
    var end: LoadingEnd? {
        if coverage == .complete || (barrierIn && liveLoadings == 0) {
            return LoadingEnd(coverage: coverage, version: version)
        }
        return nil
    }
}

/// The wait for a member loading ended without an end to report.
enum MemberLoadingWaitError: Error {
    /// The scene came to rest before the list was complete or the barrier was in with no loading live; the wait recorded
    /// the issue, naming the requests the scene held.
    case sceneRested
}

/// The barrier's budget and the live loadings.
private enum LoadingProbe: StoreQuery {
    /// `compaction_state.budget_bytes`.
    case budget
    /// The count of live `sync.loadMembers` intents.
    case liveLoadings

    /// No parameters.
    typealias Bindings = NoBindings
    /// The value.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .budget: "SELECT budget_bytes FROM compaction_state WHERE id = 1"
        case .liveLoadings: "SELECT COUNT(*) FROM intent WHERE kind = 'sync.loadMembers' AND state IN (1, 2, 3)"
        }
    }
    /// `sync` for the budget, `work` for the intents.
    var module: SchemaModuleID {
        switch self {
        case .budget: .sync
        case .liveLoadings: WorkModule.id
        }
    }
}

/// A room's `member_coverage` code, by room ID.
private enum CoverageProbe: StoreQuery {
    /// One room.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT m.member_coverage FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One member's `room_member.membership` code, by room and user ID.
private enum MemberRowProbe: StoreQuery {
    /// One member.
    case membership

    /// The room and user IDs.
    typealias Bindings = FabricStore.Parameters<String, String>
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT m.membership FROM room_member AS m JOIN room_ref AS r ON r.room_nid = m.room_nid JOIN user_ref AS u ON u.user_nid = m.user_nid
        WHERE r.room_id = ?1 AND u.user_id = ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
