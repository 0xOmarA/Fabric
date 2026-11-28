import FabricCore
import FabricE2EE
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// An encrypted send whose key shares stay pending (a to-device delivery parked or never answered) waits at most the
/// encrypted send's server bound in time online, then fails visibly as not sent because the server did not answer,
/// with Try Again, as a send whose server never answers does (UNSTABLE-10: a send waited for its shares with no end and
/// sat in its waiting line for good).
@Suite(.scratchDirectory)
struct ShareSettlementBoundTests {
    /// Mistake: pending shares waited for without end.
    @Test func pendingSharesGiveUpAtTheServerBound() {
        // Arrange
        let bound = ShareBounds.answerBound

        // Act
        let early = ShareSettlement.step(.pending, waited: bound - .seconds(1), bound: bound)
        let late = ShareSettlement.step(.pending, waited: bound, bound: bound)
        let settled = ShareSettlement.step(.settled, waited: bound * 2, bound: bound)
        let failed = ShareSettlement.step(.failed, waited: .zero, bound: bound)

        // Assert
        #expect(early == .wait)
        #expect(late == .giveUp)
        #expect(settled == .proceed)
        #expect(failed == .prepareAgain)
    }

    /// The encrypt step with its key share held pending: within the bound the message shows it waits for its key shares;
    /// a share released in time lets it leave that wait; a share still held at the bound ends it not sent, because the
    /// server did not answer.
    @Test func aHeldShareEndsTheSendNotSentAtTheBoundAndAReleasedOneLetsItLeave() async throws {
        // Arrange
        let harness = try await EncryptedCreationOrderTests.harness()
        let room = try RoomId("!held:example.org")
        try await harness.join(room, state: try EncryptedCreationOrderTests.created(of: room))
        let held = try EncryptedCreationOrderTests.text("held past the bound", in: room)
        let released = try EncryptedCreationOrderTests.text("released in time", in: room)
        let heldSend = Send(intent: try await harness.submit(held), transaction: held.transaction, share: try await Self.share(harness))
        let releasedSend = Send(intent: try await harness.submit(released), transaction: released.transaction, share: try await Self.share(harness))
        let bound = harness.context.encryption.serverWaitBound

        // Act
        let heldFirst = try await Self.encrypt(heldSend, harness)
        let releasedFirst = try await Self.encrypt(releasedSend, harness)
        let waitingPhase = try await Self.phase(of: heldSend, harness)
        await harness.time.advance(by: bound - .seconds(1))
        let heldBefore = try await Self.encrypt(heldSend, harness)
        let release = try await harness.write { txn throws(StoreFailure) in try IntentControl(kinds: harness.kinds).cancel(releasedSend.share, in: &txn) }
        let releasedAfter = try await Self.encrypt(releasedSend, harness)
        await harness.time.advance(by: .seconds(1))
        let heldAtBound = try await Self.encrypt(heldSend, harness)
        let endedPhase = try await Self.phase(of: heldSend, harness)

        // Assert
        #expect(Self.waits(heldFirst) && Self.waits(releasedFirst) && Self.waits(heldBefore))
        #expect(waitingPhase == .waiting(.keyShares))
        #expect(release == .cancelled)
        #expect(!Self.waits(releasedAfter) && !Self.gaveUp(releasedAfter), "a released share lets the send leave the wait: \(releasedAfter)")
        #expect(Self.gaveUp(heldAtBound), "a share held to the bound ends the send: \(heldAtBound)")
        #expect(endedPhase == .failed(.serverNotAnswering))
    }

    /// A send at `encrypt` and the key share it waits for.
    struct Send {
        /// The send's intent.
        let intent: IntentID
        /// Its transaction.
        let transaction: TransactionId
        /// The key-share work it waits for, held pending.
        let share: IntentID
    }

    /// Queues work that stays pending, as a key share the server never delivers: nothing runs it here, and it can be
    /// withdrawn in place (a message into another room, never sent).
    static func share(_ harness: SendHarness) async throws -> IntentID {
        try await harness.submit(try EncryptedCreationOrderTests.text("stands in for a key share", in: try RoomId("!elsewhere:example.org")))
    }

    /// Runs the encrypt step of `send` once, its shares prepared and waiting for `send.share`.
    static func encrypt(_ send: Send, _ harness: SendHarness) async throws -> SendSteps.Result {
        let steps = SendSteps(context: harness.context, emoji: .none)
        let session = OutboundSessionRef(sessionId: try MegolmSessionId("heldsession"))
        return try await harness.write { txn throws(StoreFailure) in
            guard case .found(let payload) = try IntentRecords.payload(of: send.intent, as: SendRoomEventKind.self, in: txn) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the send is not queued"))
            }
            return try steps.encrypt(payload.at(.prepared(PreparedShares(session: session, dependencies: [send.share]))), in: &txn)
        }
    }

    /// The phase the message of `send` shows.
    static func phase(of send: Send, _ harness: SendHarness) async throws -> OutgoingPhase? {
        guard case .found(let row) = try await harness.outgoing(send.transaction) else {
            return nil
        }
        return row.phase
    }

    /// Whether `result` waits at `encrypt` again.
    static func waits(_ result: SendSteps.Result) -> Bool {
        guard case .next(.encrypt, _) = result else {
            return false
        }
        return true
    }

    /// Whether `result` gave up.
    static func gaveUp(_ result: SendSteps.Result) -> Bool {
        guard case .failed(.gaveUp) = result else {
            return false
        }
        return true
    }
}
