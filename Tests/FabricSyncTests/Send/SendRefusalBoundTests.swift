import FabricCore
import FabricE2EE
import FabricProtocol
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricWork
import Synchronization
import Testing

/// A send whose decision says clear while its last check refuses clear bytes (DC 12.4; the lead's decision of
/// 2026-11-16): the refusal is final for that attempt. The item ends not sent, "This conversation is encrypted and the
/// message could not be encrypted.", with Try Again, and is never planned again by itself; until 2026-11-17 it went back
/// to its prerequisites, which made the same bytes for the same refusal, without end.
@Suite(.scratchDirectory)
struct SendRefusalBoundTests {
    /// The send's decision reads the room as it was before its encryption arrived, the store reads it encrypted: the
    /// first attempt plans the message once, is refused, and ends `couldNotEncrypt`; Try Again resumes at the request,
    /// whose frozen bytes the last check refuses again before any request, asks the decision once more and ends the
    /// same way (a decision that now says encrypt would plan it again, encrypted). Nothing leaves. The facts stop disagreeing after `StaleEncryptionFacts.limit` readings, so a send that loops ends the test
    /// instead of hanging it, and the count shows the loop.
    @Test func aDecisionTheLastCheckRefusesEndsTheAttemptNotSent() async throws {
        // Arrange
        let facts = StaleEncryptionFacts(DataCoreRoomFacts(account: SendHarness.me))
        let harness = try await SendHarness.make(binding: .bound, sendFacts: facts)
        let message = try SendHarness.text("decided clear, refused clear")
        facts.pin(try await harness.read { snapshot throws(StoreFailure) in try DataCoreRoomFacts(account: SendHarness.me).encryption(of: SendHarness.room, in: snapshot) })
        try await Refusal.encryptionSeen.apply(to: harness)

        // Act
        try await harness.submit(message)
        try await harness.settle()
        let firstReadings = facts.readings
        let first = try await harness.outgoing(message.transaction)
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: message.transaction), lane: .independent)
        try await harness.settle()
        let secondReadings = facts.readings - firstReadings
        let second = try await harness.outgoing(message.transaction)

        // Assert
        #expect(firstReadings > 0 && firstReadings <= 4, "the first attempt was planned \(firstReadings) times")
        #expect(secondReadings > 0 && secondReadings <= firstReadings, "Try Again read the room \(secondReadings) times")
        for (attempt, row) in [("first", first), ("Try Again", second)] {
            guard case .found(let record) = row else {
                Issue.record("\(attempt): the message is gone")
                continue
            }
            #expect(record.phase == .failed(.couldNotEncrypt), "\(attempt): \(record.phase)")
        }
        #expect(harness.server.puts.isEmpty, "sent: \(harness.server.puts.map(\.eventType))")
    }
}

/// DC's room facts, except that the send's decision reads a room's encryption as `pin(_:)` fixed it, `limit` times at
/// most (each reading in the writer's transaction counted), then as the store says.
final class StaleEncryptionFacts: RoomFactsSource {
    /// Readings after which the facts tell the truth, so a send that loops ends.
    static let limit = 64

    /// DC's facts.
    private let base: DataCoreRoomFacts
    /// The pinned reading and the count.
    private let state = Mutex<(pinned: RoomEncryptionFact?, readings: Int)>((nil, 0))

    /// Facts over `base`.
    init(_ base: DataCoreRoomFacts) {
        self.base = base
    }

    /// From now on the decision reads `fact`.
    func pin(_ fact: RoomEncryptionFact) {
        state.withLock { $0.pinned = fact }
    }

    /// How many times the decision read the encryption in the writer's transaction while pinned.
    var readings: Int {
        state.withLock { $0.readings }
    }

    /// The pinned reading, or the store's.
    func encryption(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomEncryptionFact {
        if let pinned = state.withLock({ $0.readings < Self.limit ? $0.pinned : nil }) {
            return pinned
        }
        return try base.encryption(of: room, in: snapshot)
    }

    /// The pinned reading, counted, or the store's.
    func encryption(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomEncryptionFact {
        let pinned = state.withLock { current -> RoomEncryptionFact? in
            guard let pinned = current.pinned, current.readings < Self.limit else {
                return nil
            }
            current.readings += 1
            return pinned
        }
        if let pinned {
            return pinned
        }
        return try base.encryption(of: room, in: txn)
    }

    /// DC's.
    func recipients(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<ShareRecipients> {
        try base.recipients(of: room, in: txn)
    }

    /// DC's.
    func historyVisibility(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<HistoryVisibility> {
        try base.historyVisibility(of: room, in: txn)
    }

    /// DC's.
    func ownMembership(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<OwnRoomMembership> {
        try base.ownMembership(of: room, in: txn)
    }

    /// DC's.
    func pendingStateRefresh(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> IntentID? {
        try base.pendingStateRefresh(of: room, in: txn)
    }
}
