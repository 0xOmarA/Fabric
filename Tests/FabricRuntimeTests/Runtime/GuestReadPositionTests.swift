import FabricAPI
import FabricAccount
import FabricCore
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// A guest's read positions (DC 9.10, 11.5): held on the Mac while it is a guest, published once it is a member. A
/// guest owned by the production app runtime (`GuestWorld`) reads Bob's rooms; the model upgrades it in place keeping
/// its token (the emulation of tuwunel when an operator gives a guest a password, EI T7). Every read follows a settle;
/// no clock moves.
@Suite(.scratchDirectory)
struct GuestReadPositionTests {
    /// The guest reads two rooms and marks one unread through the production submitter: its outbox holds one position
    /// per room, at the newest event, with no `sync.publishMarker` intent (none is created for a guest, so the
    /// coordinator's guest rule is never what keeps them local), and no receipt, read-marker, account-data or typing
    /// request of the guest's device leaves. A relaunch over the same environment keeps the outbox as it was. After the
    /// in-place upgrade the member owner publishes exactly one `m.read` receipt per room, at the newest event, which
    /// the server accepts, and nothing is left unsent.
    @Test func aGuestsReadPositionsStayOnTheMacAndArePublishedOnceItIsAMember() async throws {
        // Arrange
        let world = try await GuestWorld.make(role: .app, versions: ["v1.1", "v1.2", "v1.19"], upgrade: .inPlace(.kept))
        let first = try await world.launch()
        let bob = try InProcessPeer(connection: world.server, account: try world.model.registerUser("bob"))
        var rooms: [RoomId] = []
        var newest: [RoomId: EventId] = [:]
        for _ in 0..<2 {
            let room = try await bob.createRoom(inviting: [world.guest.userId], encrypted: false)
            await world.time.settle()
            try await first.join(room)
            for index in 0..<3 {
                newest[room] = try await bob.send(text: "message \(index)", in: room)
            }
            rooms.append(room)
        }
        await world.time.settle()
        let start = world.server.exchanges.count

        // Act
        for room in rooms {
            let event = try #require(newest[room])
            try await first.submit(
                MarkReadCommand(room: room, event: event, thread: .unthreaded, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)),
                lane: .serial(.room(room)))
        }
        try await first.submit(SetMarkedUnreadCommand(room: rooms[1], flag: .yes), lane: .serial(.room(rooms[1])))
        let held = try await GuestReadPositions.reading(of: first)
        let guestRequests = world.guestRequests(from: start)
        await first.quit()
        let relaunched = try await world.launch()
        let heldAfterRelaunch = try await GuestReadPositions.reading(of: relaunched)
        let upgradeStart = world.server.exchanges.count
        let outcome = await relaunched.upgrade(answering: .registrationToken("model-registration-token"))
        let published = try await GuestReadPositions.reading(of: relaunched)
        let receipts = world.server.exchanges.dropFirst(upgradeStart).filter { $0.request.method == .post && $0.request.path.contains("/receipt/") }
        await relaunched.quit()
        world.server.shutDown()

        // Assert
        #expect(held.outbox == rooms.compactMap { room in newest[room].map { "\(room.rawValue) \($0.rawValue)" } }.sorted())
        #expect(held.publishing == 0)
        #expect(guestRequests.filter(GuestReadPositions.isMarkerRequest).map(\.path) == [])
        #expect(heldAfterRelaunch == held)
        #expect(outcome == .upgraded)
        #expect(Set(receipts.map(\.request.path)) == Set(rooms.map { room in
            "/_matrix/client/v3/rooms/\(GuestWorld.segment(room))/receipt/m.read/\(GuestReadPositions.segment(newest[room]))"
        }))
        #expect(receipts.count == rooms.count)
        #expect(receipts.allSatisfy { GuestReadPositions.answeredOK($0.disposition) })
        #expect(published.unsent == 0)
    }
}

/// What a store holds of its read positions.
struct GuestReadPositionReading: Sendable, Equatable {
    /// The outbox's read positions, `room event`, by room.
    let outbox: [String]
    /// `sync.publishMarker` intents, in any state.
    let publishing: Int64
    /// Outbox rows not sent yet, or wanted beyond what was sent.
    let unsent: Int64
}

/// The steps of the read-position test.
enum GuestReadPositions {
    /// What `launch`'s owner's store holds of its read positions.
    static func reading(of launch: GuestLaunch) async throws -> GuestReadPositionReading {
        try await launch.owner().readers.read { snapshot throws(StoreFailure) in
            GuestReadPositionReading(
                outbox: try snapshot.query(GuestOutboxProbe.rows, NoBindings()),
                publishing: try snapshot.query(GuestPublishingProbe.count, NoBindings()).first ?? 0,
                unsent: try snapshot.query(GuestUnsentProbe.count, NoBindings()).first ?? 0)
        }.value
    }

    /// Whether `request` publishes a marker, a flag or typing.
    static func isMarkerRequest(_ request: ServerRequest) -> Bool {
        request.path.contains("/receipt/") || request.path.hasSuffix("/read_markers") || request.path.contains("/account_data/")
            || request.path.contains("/typing/")
    }

    /// Whether an exchange was answered 200.
    static func answeredOK(_ disposition: ExchangeDisposition) -> Bool {
        if case .answered(status: 200, by: _) = disposition {
            return true
        }
        return false
    }

    /// `event`'s ID as one path segment, percent-encoded as on the wire.
    static func segment(_ event: EventId?) -> String {
        guard let event else {
            return ""
        }
        return event.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? event.rawValue
    }
}

/// The read positions of a store's outbox.
private enum GuestOutboxProbe: StoreQuery {
    /// `room event`, by room: `kind` 1 is the read receipt.
    case rows

    /// No parameters.
    typealias Bindings = NoBindings
    /// A row.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id || ' ' || e.event_id FROM receipt_outbox AS o JOIN room_ref AS r ON r.room_nid = o.room_nid
        JOIN event_ref AS e ON e.event_nid = o.event_nid WHERE o.kind = 1 ORDER BY r.room_id
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The outbox rows not sent yet.
private enum GuestUnsentProbe: StoreQuery {
    /// The count.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM receipt_outbox WHERE sent_key IS NULL OR desired_key > sent_key" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A store's marker publications.
private enum GuestPublishingProbe: StoreQuery {
    /// `sync.publishMarker` intents, in any state.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM intent WHERE kind = 'sync.publishMarker'" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
