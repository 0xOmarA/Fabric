import FabricAccount
import FabricCore
import FabricE2EE
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The owner's wait for outbound crypto (EI 1.7): `GateCustody.awaitOutboundAllowed()` returns once the identity gate
/// is confirmed and the custody mirror is writable. Key uploads, key claims, to-device sends and channel repairs wait
/// there with no time bound, so a mirror that turns writable without waking the wait holds them for the rest of the
/// lease, and a wait that returned before the gate was confirmed would let them produce outbound crypto from a store
/// that may have been rolled back. The mirror is a stand-in whose state changes at an exact step of the wait; the gate
/// is a confirmed one over `RuntimeUnit`'s store, or a stand-in read whose first answer is a failure.
@Suite(.scratchDirectory)
struct OutboundCustodyWaitTests {
    /// The mirror is unavailable when the custody reads it and turns writable as that read returns, before the custody
    /// takes its next step. The wait ends, after a second read finds the mirror writable: it subscribed to the mirror's
    /// changes before it read. A wait that read first and subscribed after would hear nothing of the change and wait for
    /// the next one, which never comes.
    @Test
    func theWaitEndsWhenTheMirrorTurnsWritableJustAfterItsRead() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try IdentityBindingStore.confirmGateLocally(in: &txn) }
        let readers = try ReaderPool(
            store: StoreLocation(root: unit.paths, account: account.key), connections: ReaderCount(1), profile: .host,
            sealing: unit.custodian.sealingKey(for: account.key))
        let mirror = WritableAfterFirstRead()
        let custody = GateCustody(
            gate: IdentityGateObserver(readers: readers, feed: ChangeFeed(), time: time.timeSource), mirror: mirror,
            initial: .unavailable(.interactionRequired))
        let allowed = AllowedFlag()

        // Act
        let waiting = time.activity.root("test.outboundWait") {
            await custody.awaitOutboundAllowed()
            allowed.set()
        }
        await time.settle()
        let allowedOnceSettled = allowed.isSet
        waiting.cancel()
        await waiting.value

        // Assert
        #expect(mirror.answers == [.unavailable(.interactionRequired), .writable])
        #expect(allowedOnceSettled)
    }

    /// After a reboot the gate is pending and the mirror writable. The first read of the gate fails (the store is
    /// busy): the wait does not return, and reads the gate again after the first back-off, which finds it pending. It
    /// returns only after the gate is confirmed and the commit that confirmed it (marking `trust`) wakes it. A wait
    /// that took the failed read for an answer would go on to the writable mirror and return at once.
    @Test
    func aGateReadThatFailsHoldsTheWaitUntilTheGateIsConfirmed() async throws {
        // Arrange
        let time = ManualTimeSource()
        let feed = ChangeFeed()
        let gate = FailsFirstGate()
        let custody = GateCustody(
            gate: IdentityGateObserver(feed: feed, time: time.timeSource) { () async throws(StoreFailure) -> IdentityGateState in try gate.read() },
            mirror: AlwaysWritable(), initial: .writable)
        let allowed = AllowedFlag()
        let waiting = time.activity.root("test.outboundWait") {
            await custody.awaitOutboundAllowed()
            allowed.set()
        }
        await time.settle()
        let afterTheFailure = (allowed: allowed.isSet, reads: gate.reads)

        // Act
        await time.advance(by: IdentityGateObserver.firstRetry)
        let afterTheRetry = (allowed: allowed.isSet, reads: gate.reads)
        gate.confirm()
        feed.publish(
            CommitRecord(
                commitSeq: try CommitSeq(1), generation: try OwnershipGeneration(1), origin: .otherProcess, changes: DirtySet([.trust: [.account]])))
        await time.settle()
        let afterTheConfirmation = (allowed: allowed.isSet, reads: gate.reads)
        waiting.cancel()
        await waiting.value

        // Assert
        #expect(!afterTheFailure.allowed)
        #expect(afterTheFailure.reads == 1)
        #expect(!afterTheRetry.allowed)
        #expect(afterTheRetry.reads == 2)
        #expect(afterTheConfirmation.allowed)
        #expect(afterTheConfirmation.reads == 3)
    }
}

/// An identity gate read whose first answer is a failure (`busy`); after it, the gate is pending until `confirm()`.
private final class FailsFirstGate: Sendable {
    /// The reads so far and whether the gate is confirmed.
    private let state = Mutex((reads: 0, confirmed: false))

    /// The reads so far.
    var reads: Int {
        state.withLock { $0.reads }
    }

    /// The gate is confirmed from now on.
    func confirm() {
        state.withLock { $0.confirmed = true }
    }

    /// Fails the first time, then reads `pending` until `confirm()`, `confirmed` after.
    func read() throws(StoreFailure) -> IdentityGateState {
        let (reads, confirmed) = state.withLock { state -> (Int, Bool) in
            state.reads += 1
            return (state.reads, state.confirmed)
        }
        guard reads > 1 else {
            throw .busy
        }
        return confirmed ? .confirmed : .pending
    }
}

/// A custody mirror that is always writable.
private final class AlwaysWritable: CustodyMirrorReading {
    /// The state changes, of which there are none.
    private let changes = TrackedFanOut<MirrorState>(buffering: .unbounded)

    /// Writable.
    var state: MirrorState {
        get async { .writable }
    }

    /// The states announced from now on: none.
    func stateChanges() -> TrackedStream<MirrorState> {
        changes.subscribe()
    }

    /// Never asked: the test sends nothing.
    func ensure(atLeast watermark: CustodyWatermark) async -> MirrorWait {
        .cancelled
    }
}

/// A custody mirror that is unavailable until its state is first read: that read answers `unavailable`, and the mirror
/// turns writable and announces it before the answer reaches the reader. It records every answer.
private final class WritableAfterFirstRead: CustodyMirrorReading {
    /// The state changes.
    private let changes = TrackedFanOut<MirrorState>(buffering: .unbounded)
    /// The answers so far.
    private let answered = Mutex<[MirrorState]>([])

    /// The answers so far, in order.
    var answers: [MirrorState] {
        answered.withLock { $0 }
    }

    /// `unavailable` the first time, then `writable`; the first read announces `writable` before it answers.
    var state: MirrorState {
        get async {
            let (answer, turned) = answered.withLock { answers -> (MirrorState, Bool) in
                let answer: MirrorState = answers.isEmpty ? .unavailable(.interactionRequired) : .writable
                answers.append(answer)
                return (answer, answers.count == 1)
            }
            if turned {
                changes.publish(.writable)
            }
            return answer
        }
    }

    /// The states announced from now on.
    func stateChanges() -> TrackedStream<MirrorState> {
        changes.subscribe()
    }

    /// Never asked: the test sends nothing.
    func ensure(atLeast watermark: CustodyWatermark) async -> MirrorWait {
        .cancelled
    }
}

/// Whether the wait returned.
private final class AllowedFlag: Sendable {
    /// Set once the wait returned.
    private let state = Mutex(false)

    /// Whether the wait returned.
    var isSet: Bool {
        state.withLock { $0 }
    }

    /// The wait returned.
    func set() {
        state.withLock { $0 = true }
    }
}
