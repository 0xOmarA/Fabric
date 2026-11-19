import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// An answer to another own device's room-key request counts as given only once it left (EI 1.22; the audit's S-5):
/// the forward over Olm leaves the request `answering` with the to-device intent that carries it; the send marks it
/// `answered` (`IncomingRequestStore.delivered`, called by `SendToDeviceKind.record`), an intent that ended without it
/// leaving makes it `undelivered`, which the same request delivered again opens again, and a cancellation that arrives
/// while it is answering closes it and keeps the answer from leaving. Before, the request read `answered` as soon as the
/// answer was queued, whatever happened to it.
@Suite(.scratchDirectory)
struct AnswerDeliveryTests {
    /// The forward reads answering, and answered once the send records it.
    @Test func aForwardCountsAsAnsweredOnlyOnceItLeft() async throws {
        // Arrange
        let setUp = try await Self.answering()

        // Act
        let before = try await Self.states(setUp.unit)
        let batch = setUp.batch
        try await setUp.unit.write { txn throws(StoreFailure) in try IncomingRequestStore.delivered(batch: batch, in: &txn) }
        let after = try await Self.states(setUp.unit)

        // Assert
        #expect(before == RequestStates(answering: 1, answered: 0, undelivered: 0, open: 0, cancelled: 0))
        #expect(after == RequestStates(answering: 0, answered: 1, undelivered: 0, open: 0, cancelled: 0))
    }

    /// The intent carrying the forward ends without it leaving (cancelled here, as a failed claim or send ends it): the
    /// answer job marks the request undelivered, and the same request delivered again opens again and is answered again.
    @Test func anAnswerThatNeverLeftIsUndeliveredAndTheRequestOpensAgain() async throws {
        // Arrange
        let setUp = try await Self.answering()
        let batch = setUp.batch
        let kinds = setUp.unit.unit.kinds
        try await setUp.unit.write { txn throws(StoreFailure) in _ = try IntentControl(kinds: kinds).cancel(batch, in: &txn) }

        // Act
        let job = AnswerRequestsJob(device: setUp.unit.unit.own, creator: setUp.unit.creator)
        let planned = try await setUp.unit.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        guard case .chunk(let plan) = planned else {
            Issue.record("the undelivered answer was not noticed")
            return
        }
        _ = try await setUp.unit.write { txn throws(StoreFailure) in try job.commit(plan, in: &txn) }
        let swept = try await Self.states(setUp.unit)
        _ = try await DecryptionServiceTests.applyToDevice([setUp.request], in: setUp.unit)
        let reopened = try await Self.states(setUp.unit)

        // Assert
        #expect(swept == RequestStates(answering: 0, answered: 0, undelivered: 1, open: 0, cancelled: 0))
        #expect(reopened == RequestStates(answering: 0, answered: 0, undelivered: 0, open: 1, cancelled: 0))
    }

    /// The requester cancels while the forward is answering: the request is cancelled and the send carries nothing.
    @Test func aCancellationWhileAnsweringKeepsTheAnswerFromLeaving() async throws {
        // Arrange
        let setUp = try await Self.answering()
        let cancellation: JSONValue = [
            "sender": setUp.unit.unit.own.user.jsonValue(), "type": "m.room_key_request",
            "content": ["action": "request_cancellation", "requesting_device_id": "TRUSTED", "request_id": "r1"],
        ]

        // Act
        _ = try await DecryptionServiceTests.applyToDevice([cancellation], in: setUp.unit)
        let states = try await Self.states(setUp.unit)
        let batch = setUp.batch
        let cancelled = try await setUp.unit.read { snapshot throws(StoreFailure) in try IncomingRequestStore.isCancelledAnswer(batch: batch, in: snapshot) }

        // Assert
        #expect(states == RequestStates(answering: 0, answered: 0, undelivered: 0, open: 0, cancelled: 1))
        #expect(cancelled)
    }

    /// A unit whose trusted own device asked for a session this device holds, and the answer job's chunk that queued the
    /// forward.
    static func answering() async throws -> AnsweringSetUp {
        let unit = try await KeySharingTests.ownDevices()
        let initial = try Megolm.newOutbound()
        let bob = try UserId("@bob:fabric.test")
        _ = try await unit.deliver(initial, creator: try UnitCreator.of(bob), provenance: .backup(try BackupVersion("1")))
        let held = try MegolmSessionIdText.of(initial)
        let request = KeySharingTests.incoming(from: unit.unit.own.user, device: "TRUSTED", id: "r1", session: held.rawValue, room: unit.room)
        _ = try await DecryptionServiceTests.applyToDevice([request], in: unit)
        let job = AnswerRequestsJob(device: unit.unit.own, creator: unit.creator)
        _ = try await unit.write { txn throws(StoreFailure) in try job.commit(20, in: &txn) }
        return AnsweringSetUp(unit: unit, request: request, batch: try await batch(in: unit))
    }

    /// The intent carrying the one queued answer.
    static func batch(in unit: DecryptionUnit) async throws -> IntentID {
        let bytes = try await unit.read { snapshot throws(StoreFailure) -> [UInt8]? in try snapshot.query(AnswerBatch.of, NoBindings()).first }
        return try IntentID(bytes: try #require(bytes))
    }

    /// The requests by state.
    static func states(_ unit: DecryptionUnit) async throws -> RequestStates {
        try await unit.read { snapshot throws(StoreFailure) in
            RequestStates(
                answering: try IncomingRequestStore.count(in: .answering, in: snapshot), answered: try IncomingRequestStore.count(in: .answered, in: snapshot),
                undelivered: try IncomingRequestStore.count(in: .undelivered, in: snapshot), open: try IncomingRequestStore.count(in: .open, in: snapshot),
                cancelled: try IncomingRequestStore.count(in: .cancelled, in: snapshot))
        }
    }
}

/// The unit, the request and the intent carrying its forward.
struct AnsweringSetUp {
    /// The unit.
    let unit: DecryptionUnit
    /// The request as the trusted device sent it.
    let request: JSONValue
    /// The intent carrying the forward.
    let batch: IntentID
}

/// How many requests are in each state.
struct RequestStates: Equatable {
    /// Answering.
    let answering: Int64
    /// Answered.
    let answered: Int64
    /// Undelivered.
    let undelivered: Int64
    /// Open.
    let open: Int64
    /// Cancelled.
    let cancelled: Int64
}

/// The intent carrying the one answering request's answer.
private enum AnswerBatch: StoreQuery {
    /// The read.
    case of

    /// None.
    typealias Bindings = NoBindings
    /// The intent's ID bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT answer_batch FROM incoming_request WHERE state = 5 AND answer_batch IS NOT NULL" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
