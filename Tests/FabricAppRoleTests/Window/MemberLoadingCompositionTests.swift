import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Testing

/// A lazily loaded room's whole member list through the production composition (DC 9.3 "fetch on open"; spec
/// "Lazy-loading room members"; R169): an unencrypted room the user only reads, where Bob, Carol and Dave are members
/// and only Bob has spoken, so the store holds the member events of the user, Alice and Bob. Opening View › Members, or
/// starting a mention in its composer, submits `sync.loadMembers`; the owner reads `GET /members` once and the list
/// becomes complete with Carol and Dave. Before, it stayed labelled "Loading all members" for good.
///
/// No wait has a clock: each test runs frames until the list shows what the store holds (the model's first read, which
/// asks for the whole list), waits for the `/members` request on the wire, then for the store's coverage at the
/// account's commits (`CommitWait`), then for the frames that drop the list's "Loading all members" line.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MemberLoadingCompositionTests {
    /// The lazily loaded room.
    nonisolated static let room = try! RoomId("!crowd:fabric.test")
    /// The path of its `/members`.
    nonisolated static let membersPath = "/_matrix/client/v3/rooms/!crowd:fabric.test/members"
    /// Bob, who spoke.
    nonisolated static let bob = try! UserId("@bob:fabric.test")
    /// Carol and Dave, who never spoke.
    nonisolated static let quiet = [try! UserId("@carol:fabric.test"), try! UserId("@dave:fabric.test")]

    /// View › Members on the lazily loaded room sends one `GET /members`, and the list then shows all five members and
    /// is no longer labelled partial.
    @Test func openingAPartialMemberListLoadsAllMembers() async throws {
        // Arrange
        let open = try await Self.launch()
        await open.waitUntilOwned()
        open.session.open(Self.room, origin: .keyboard)
        let before = try await Self.coverage(in: open)

        // Act
        open.window.perform(.members)
        let members = open.window.inspector.shown as? MemberListViewController
        await open.scene.settle { members?.displayed.isEmpty == false }
        let firstShown = members?.displayed.count
        let firstStatus = members?.statusText
        await open.scene.transport.waitForRequests(1, .get, prefix: Self.membersPath)
        await Self.untilComplete(in: open)
        await open.scene.settle { members?.statusText == nil }
        let shown = Set(members?.displayed.map(\.id) ?? [])
        let requests = open.scene.transport.count(.get, Self.membersPath)
        await open.close()

        // Assert
        #expect(before == .partial)
        #expect(firstShown == 3)
        #expect(firstStatus != nil)
        #expect(shown == Set([AppScene.me, AppScene.alice, Self.bob] + Self.quiet))
        #expect(requests == 1)
    }

    /// Typing "@Da" in the lazily loaded room's composer starts a mention completion, which sends one `GET /members`; the
    /// store then holds Dave, who never spoke, and the list is complete.
    @Test func mentionCompletionInAPartialRoomLoadsAllMembers() async throws {
        // Arrange
        let open = try await Self.launch()
        await open.waitUntilOwned()
        open.session.open(Self.room, origin: .keyboard)
        guard case .room(_, _, let composer) = open.session.shown else {
            Issue.record("the room is not shown")
            await open.close()
            return
        }

        // Act
        composer.textView.insertText("@Da", replacementRange: NSRange(location: NSNotFound, length: 0))
        await open.scene.transport.waitForRequests(1, .get, prefix: Self.membersPath)
        await Self.untilComplete(in: open)
        let dave = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try snapshot.query(MemberRowProbe.membership, FabricStore.Parameters(Self.room.rawValue, "@dave:fabric.test")).first
        }
        let requests = open.scene.transport.count(.get, Self.membersPath)
        await open.close()

        // Assert
        #expect(dave == FabricStore.Membership.join.rawValue)
        #expect(requests == 1)
    }

    /// Launches over the lazily loaded room, with Bob's message in it, and scripts its `/members` answer.
    static func launch() async throws -> OpenWindow {
        try await OpenWindow.launch(rooms: 0) { scene, account in
            try await scene.join([SceneRoom(room: room, name: "Crowd", others: [bob], members: .lazy)], in: account.key)
            try await scene.sync([.text("$bob-spoke:fabric.test", in: room, body: "hello", at: 1_700_000_100_000)], in: account.key)
            let everyone = [AppScene.me, AppScene.alice, bob] + quiet
            let events = everyone.enumerated().map { index, user in
                #"{"event_id":"$crowd-all-\#(index)","room_id":"\#(room.rawValue)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#
            }
            scene.transport.answer(.get, membersPath, status: 200, body: #"{"chunk":[\#(events.joined(separator: ","))]}"#)
        }
    }

    /// The room's member coverage in the store.
    static func coverage(in open: OpenWindow) async throws -> MemberCoverage? {
        let code = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try snapshot.query(CoverageProbe.ofRoom, room.rawValue).first
        }
        return code.flatMap(MemberCoverage.init(rawValue:))
    }

    /// Returns once the store says the room's member list is complete, reading it now and at every commit of the
    /// account's feed.
    static func untilComplete(in open: OpenWindow) async {
        _ = await CommitWait.until(feed: open.session.surface.feed) { () async -> Bool? in
            (try? await coverage(in: open)) == .complete ? true : nil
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
