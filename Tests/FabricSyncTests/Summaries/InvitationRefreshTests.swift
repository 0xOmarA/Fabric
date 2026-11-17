import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// An invitation an older build stored keeps no picture from another server once the store is upgraded (hostile-input
/// A6, B18): the version-12 refold names it, and its job computes the invitation's summary again by today's rules.
@Suite(.scratchDirectory)
struct InvitationRefreshTests {
    /// The room's picture on Mallory's server.
    static let picture = "mxc://evil.example/face"

    /// A direct-chat invitation from Mallory whose stored row (as an older build wrote it) holds the room's picture on
    /// Mallory's server: after the refold the row holds no picture, the invitation is titled by its inviter, and the room
    /// is no longer named for the refold.
    @Test func aStoredInvitationIsSummarisedAgainByTodaysRules() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("olderinvite")
        try await fixture.invite(
            room,
            stripped: [
                #"{"type":"m.room.name","state_key":"","sender":"@mallory:evil.example","content":{"name":"Alice Smith"}}"#,
                #"{"type":"m.room.avatar","state_key":"","sender":"@mallory:evil.example","content":{"url":"\#(Self.picture)"}}"#,
                #"{"type":"m.room.member","state_key":"@mallory:evil.example","sender":"@mallory:evil.example","content":{"membership":"join","displayname":"Mallory"}}"#,
                #"{"type":"m.room.member","state_key":"@me:example.org","sender":"@mallory:evil.example","content":{"membership":"invite","is_direct":true}}"#,
            ])
        _ = try await fixture.writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            try txn.execute(OlderInvitationRow.picture, Parameters(nid, Self.picture), effect: .bookkeeping)
            try txn.execute(OlderInvitationRefold.named, nid, effect: .bookkeeping)
        }
        let before = try await fixture.summary(room)?.avatar?.rawValue

        // Act
        var jobs = DeferredJobRegistry()
        try jobs.register(MemberNameRefoldJob())
        _ = try await JobDrain(writer: fixture.writer, readers: fixture.readers, jobs: jobs, role: .app, time: ManualTimeSource().timeSource)
            .drainAvailable()
        let after = try await fixture.summary(room)

        // Assert
        #expect(before == Self.picture)
        #expect(after?.avatar == nil)
        #expect(after?.displayName == .invitedBy(UserText("Mallory")))
    }
}

/// An older build's stored picture of an invitation's row.
private enum OlderInvitationRow: StoreStatement {
    /// The stored picture.
    case picture

    /// The room and the picture.
    typealias Bindings = Parameters<RoomNid, String>

    /// The SQL.
    var sql: StaticString { "UPDATE room_summary SET avatar_mxc = ?2 WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The refold's name of a room, as the version-12 upgrade puts it.
private enum OlderInvitationRefold: StoreStatement {
    /// The room named.
    case named

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "INSERT INTO member_name_refold (room_nid) VALUES (?1)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
