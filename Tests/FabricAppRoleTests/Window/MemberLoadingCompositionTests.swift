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
import Testing

/// A lazily loaded room's whole member list through the production composition (DC 9.3 "fetch on open"; spec
/// "Lazy-loading room members"; R169): an unencrypted room the user only reads, where Bob, Carol and Dave are members
/// and only Bob has spoken, so the store holds the member events of the user, Alice and Bob. Opening View › Members
/// submits `sync.loadMembers`; the owner reads `GET /members` once and the list
/// becomes complete with Carol and Dave. Before, it stayed labelled "Loading all members" for good.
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
    /// View › Members on the lazily loaded room sends one `GET /members`, and the list then shows all five members and
    /// is no longer labelled partial.
    @Test func openingAPartialMemberListLoadsAllMembers() async throws {
        let open = try await Self.launch()
        await open.waitUntilOwned()
        await open.openRoom(Self.room)
        let before = try await Self.coverage(in: open)

        open.window.perform(.members)
        let members = open.window.inspector.shown as? MemberListViewController
        await open.scene.settle { members == nil || members?.displayed.isEmpty == false }
        let firstShown = members?.displayed.count
        let firstStatus = members?.statusText
        await open.scene.settle { members?.displayed.count == 5 && members?.statusText == nil }
        let after = try await Self.coverage(in: open)
        let shown = Set(members?.displayed.map(\.id) ?? [])
        let status = members?.statusText
        let requests = open.scene.transport.count(.get, Self.membersPath)
        await open.close()

        #expect(before == .partial)
        #expect(firstShown == 3)
        #expect(firstStatus != nil)
        #expect(after == .complete)
        #expect(shown == Set([AppScene.me, AppScene.alice, Self.bob] + Self.silent))
        #expect(status == nil)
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
            try snapshot.query(coverageProbe, room.rawValue).first
        }
        return code.flatMap(MemberCoverage.init(rawValue:))
    }
}

/// A room's `member_coverage` code, by room ID.
/// Binds the room ID.
private let coverageProbe: some StoreQuery<String, Int64> = SyncModule.query(
    "SELECT m.member_coverage FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1"
)
