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
/// lease. The gate is a confirmed one over `RuntimeUnit`'s store; the mirror is a stand-in whose state changes at an
/// exact step of the wait.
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
            gate: IdentityGateObserver(readers: readers, feed: ChangeFeed()), mirror: mirror, initial: .unavailable(.interactionRequired))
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
