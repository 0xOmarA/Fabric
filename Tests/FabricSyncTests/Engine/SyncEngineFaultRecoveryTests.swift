import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The loop has no terminal state while the session is valid (C16; DC 6.3 failure table, 6.9; backbone 2.7): after
/// each request failure the engine asks again and applies what the next answer carries. The script answers each
/// request with exactly the failure FabricNet reports for the fault (a wake's new network epoch ends a long poll with
/// `networkChanged`, `EpochTests`; an HTML 500 is `serverUnavailable`; a server that never sends a first byte runs into
/// the deadline, `timedOutAfterSend`, `DeadlineTests`), and backoff runs on the store's manual clock. A full disk is
/// `FabricIntegrationTests.DiskFullEncryptionTests`.
@Suite(.scratchDirectory)
struct SyncEngineFaultRecoveryTests {
    /// A long poll ended by a wake is asked again at once; an HTML 500 and a request whose first byte never came back
    /// off 2 s each at the user-visible profile (the counter starts over after each applied answer), 4 s of the manual
    /// clock in all. After each fault the next answer's message is placed once, every request after a fault asks from
    /// the same position as the failed one, and the loop ends only with the terminating stop.
    @Test func loopOutlastsAWakeAnHtml500AndASilentServerAndPlacesEachNextMessage() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.enqueue([
            .body(Self.response(next: "s1", message: "before", joining: true)),
            .failure(.connectivity(.networkChanged)),
            .body(Self.response(next: "s2", message: "after the wake", joining: false)),
            .failure(.serverUnavailable(status: 500)),
            .body(Self.response(next: "s3", message: "after the 500", joining: false)),
            .failure(.outcomeUnknown(.timedOutAfterSend)),
            .body(Self.response(next: "s4", message: "after the silence", joining: false)),
        ])
        let observer = LoopObserver()

        // Act
        let stop = try await local.apply(through: "s4", observer: observer, sleeps: .wake)
        let placements = try await local.read { snapshot throws(StoreFailure) in
            try ["before", "after the wake", "after the 500", "after the silence"].map { body throws(StoreFailure) in
                try snapshot.query(RecoveryPlacements.ofEvent, Self.eventId(of: body)).first ?? 0
            }
        }

        // Assert
        let backoffs = observer.recordedActivities.filter { activity in
            if case .backingOff = activity { true } else { false }
        }
        #expect(local.server.requests.map(\.since?.rawValue) == [nil, "s1", "s1", "s2", "s2", "s3", "s3", "s4"])
        #expect(backoffs == [.backingOff(.failure(.serverTransient)), .backingOff(.failure(.outcomeUnknown))])
        #expect(local.time.continuous.now.offset == .seconds(4))
        #expect(placements == [1, 1, 1, 1])
        #expect(stop == .terminating)
    }

    /// The room `!recovery:example.org`, with its state when `joining`, and one message of bob, moving to `next`.
    private static func response(next: String, message: String, joining: Bool) -> [UInt8] {
        let room = "!recovery:example.org"
        let bob = "@bob:example.org"
        let state = joining ? SyntheticSync.baseState(room: room, creator: bob, encrypted: false) + [SyntheticSync.ownJoin(of: room, user: LocalEngine.me.rawValue)] : []
        let timeline = [SyntheticSync.message(eventId(of: message), sender: bob, body: message)]
        return SyntheticSync.response(nextBatch: next, joined: [SyntheticSync.room(room, state: state, timeline: timeline)])
    }

    /// The event ID of the message `body`.
    private static func eventId(of body: String) -> String {
        "$" + body.replacingOccurrences(of: " ", with: "-")
    }
}

/// The timeline placements of one event.
private enum RecoveryPlacements: StoreQuery {
    /// By event ID.
    case ofEvent

    /// The event ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM timeline_item t JOIN event_ref r ON r.event_nid = t.event_nid WHERE r.event_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
