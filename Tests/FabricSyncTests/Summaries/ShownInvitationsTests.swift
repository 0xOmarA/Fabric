import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// What Decline All Invitations… declines (hostile-input B17): every invitation the Invitations section lists, read
/// from the store, and nothing else: never a request to join, never an invitation dismissed on this Mac, never one
/// from an ignored user.
@Suite(.scratchDirectory)
struct ShownInvitationsTests {
    /// Four invitations: one stays an invitation, one is dismissed, one became a request to join, one is from an
    /// ignored user; only the first is listed.
    @Test func onlyListedInvitationsAreDeclinedByDeclineAll() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let rooms = ["listed", "dismissed", "request", "ignored"].map { RoomID.make($0) }
        for (index, room) in rooms.enumerated() {
            let inviter = index == 3 ? "@spam:evil.example" : "@mallory:evil.example"
            try await fixture.invite(
                room,
                stripped: [#"{"type":"m.room.member","state_key":"@me:example.org","sender":"\#(inviter)","content":{"membership":"invite"}}"#])
        }
        let spam = try UserId("@spam:evil.example")
        _ = try await fixture.writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            try txn.execute(OlderRows.dismiss, try txn.intern(rooms[1]), effect: .bookkeeping)
            try txn.execute(OlderRows.request, try txn.intern(rooms[2]), effect: .bookkeeping)
            try txn.execute(IgnoredRow.ignore, try txn.intern(spam), effect: .bookkeeping)
        }

        // Act
        let listed = try await fixture.read { snapshot throws(StoreFailure) in try ShownInvitations.rooms(in: snapshot) }

        // Assert
        #expect(listed == [rooms[0]])
    }
}

/// Rows the test writes for a room as the store's own writers would: a dismissal of its current invitation, and its own
/// membership turned into a request to join.
private enum OlderRows: StoreStatement {
    /// Dismisses the room's invitation on this Mac.
    case dismiss
    /// Makes the room's invitation a request to join.
    case request

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .dismiss: "INSERT INTO invite_dismissal (room_nid, digest, reason) SELECT room_nid, digest, 1 FROM room_invite WHERE room_nid = ?1"
        case .request: "UPDATE room_meta SET own_membership = 3 WHERE room_nid = ?1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A user on the ignore list, as the account data's writer records one.
private enum IgnoredRow: StoreStatement {
    /// Ignores the user.
    case ignore

    /// The user.
    typealias Bindings = UserNid

    /// The SQL.
    var sql: StaticString { "INSERT INTO ignored_user (user_nid, since_commit) VALUES (?1, 0)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
