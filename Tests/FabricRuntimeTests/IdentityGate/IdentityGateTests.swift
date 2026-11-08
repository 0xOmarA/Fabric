import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// The identity gate's acquisition step (EI 1.7): a boot-session change pends the gate, marks every outbound
/// session retiring, jumps the key counter and queues one confirmation; an acquisition within the same boot
/// session writes nothing.
@Suite(.scratchDirectory)
struct IdentityGateTests {
    /// The first acquisition of a new boot session records it with the gate pending, marks the outbound sessions
    /// of both rooms retiring, moves the counter from 51 to 2^32 and creates one `e2ee.confirmIdentity`
    /// intent. A second acquisition in that boot session changes nothing, and a further boot change while the
    /// confirmation is still live jumps the counter again to 2^33 but finds the same intent.
    @Test func bootSessionChangePendsGateRetiresSessionsAndJumpsCounter() async throws {
        // Arrange
        let unit = try await GateUnit.make()
        let rooms = try ["!one:fabric.test", "!two:fabric.test"].map { try RoomId($0) }
        try await unit.write { txn throws(StoreFailure) in
            for room in rooms {
                _ = try OutboundMegolm.create(room: try txn.intern(room), in: &txn)
            }
            _ = try OlmAccountStore.reserveKeyIds(try lifted { () throws(PreKeyIdError) in try KeyIdCount(51) }, in: &txn)
        }
        let counterBefore = try await unit.keyCounter()
        let second = try GateUnit.boot(0x02)

        // Act
        let changed = try await unit.acquire(in: second)
        let bindingAfterChange = try await unit.binding()
        let marksAfterChange = try await unit.retirements(of: rooms)
        let again = try await unit.acquire(in: second)
        let counterAfterAgain = try await unit.keyCounter()
        let third = try await unit.acquire(in: try GateUnit.boot(0x03))

        // Assert
        #expect(counterBefore.value == 51)
        guard case .bootSessionChanged(let change) = changed, case .bootSessionChanged(let thirdChange) = third else {
            Issue.record("expected two boot-session changes, got \(changed) and \(third)")
            return
        }
        #expect(change.keyCounter.value == 1 << 32)
        #expect(bindingAfterChange.bootSession == second)
        #expect(bindingAfterChange.gate == .pending)
        #expect(marksAfterChange == [.retiring, .retiring])
        #expect(again == .sameBootSession(.pending))
        #expect(counterAfterAgain.value == 1 << 32)
        #expect(thirdChange.keyCounter.value == 1 << 33)
        #expect(thirdChange.confirmation == change.confirmation)
        #expect(try await unit.confirmations() == [.pending: 1])
    }

    /// An acquisition in the boot session the store already handled (a relaunch, a handover) leaves the gate
    /// confirmed, the outbound session active, the counter where it was and queues nothing (C31, R1-P9).
    @Test func sameBootSessionAcquisitionWritesNothing() async throws {
        // Arrange
        let unit = try await GateUnit.make()
        let room = try RoomId("!kept:fabric.test")
        try await unit.write { txn throws(StoreFailure) in _ = try OutboundMegolm.create(room: try txn.intern(room), in: &txn) }
        let before = try await unit.binding()
        let counterBefore = try await unit.keyCounter()

        // Act
        let acquisition = try await unit.acquire(in: before.bootSession)

        // Assert
        #expect(acquisition == .sameBootSession(.confirmed))
        #expect(try await unit.binding() == before)
        #expect(try await unit.keyCounter() == counterBefore)
        #expect(try await unit.retirements(of: [room]) == [.active])
        #expect(try await unit.confirmations().isEmpty)
    }
}

/// The marker merge of `e2ee.confirmIdentity` against DC's `advanceMarker` rule (EI 1.7, DC 13.3).
@Suite(.scratchDirectory)
struct ConfirmIdentityMergeTests {
    /// One marker the server may hold when the confirmation runs, and what must follow.
    struct MarkerCase: Sendable, CustomTestStringConvertible {
        /// The case's name.
        let name: String
        /// The marker's content for a store `store` at watermark `watermark`, `nil` for an absent marker.
        let content: @Sendable (_ store: String, _ watermark: UInt64) -> String?
        /// What the confirmation must do.
        let expected: MarkerExpectation

        /// The name.
        var testDescription: String { name }
    }

    /// The outcome a marker case must have.
    enum MarkerExpectation: Sendable, Equatable {
        /// The gate is confirmed after this many writes, and the marker then names the store at its watermark.
        case confirmed(puts: Int)
        /// The store is retired for this reason without any write, and the marker is left as it was.
        case retired(MarkerRetirement)
    }

    /// Every precondition outcome of DC 13.3's rule.
    static let cases: [MarkerCase] = [
        MarkerCase(name: "absent", content: { _, _ in nil }, expected: .confirmed(puts: 1)),
        MarkerCase(
            name: "same store, lower watermark",
            content: { store, watermark in #"{"store_id":"\#(store)","watermark":\#(watermark - 1),"v":1,"kept":true}"# },
            expected: .confirmed(puts: 1)),
        MarkerCase(
            name: "same store, same watermark",
            content: { store, watermark in #"{"store_id":"\#(store)","watermark":\#(watermark),"v":1}"# }, expected: .confirmed(puts: 0)),
        MarkerCase(
            name: "same store, higher watermark",
            content: { store, watermark in #"{"store_id":"\#(store)","watermark":\#(watermark + 5),"v":1}"# },
            expected: .retired(.serverAhead)),
        MarkerCase(
            name: "another store",
            content: { _, watermark in #"{"store_id":"ffeeddccbbaa99887766554433221100","watermark":\#(watermark),"v":1}"# },
            expected: .retired(.storeIdentityConflict)),
        MarkerCase(name: "not a marker", content: { _, _ in #"{"note":"written by someone else"}"# }, expected: .retired(.storeIdentityConflict)),
    ]

    /// After a boot-session change the confirmation reads the marker, merges `advanceMarker` for this store at
    /// its watermark (2, after two transactions that created outbound sessions) and either confirms the gate, writing the marker when it
    /// is behind and keeping its unknown fields, or retires the store with the right reason, writing nothing,
    /// leaving the marker as it was and the gate pending.
    @Test(arguments: cases)
    func markerPreconditionConfirmsOrRetires(_ marker: MarkerCase) async throws {
        // Arrange
        let unit = try await GateUnit.make()
        for room in try ["!a:fabric.test", "!b:fabric.test"].map({ try RoomId($0) }) {
            try await unit.write { txn throws(StoreFailure) in _ = try OutboundMegolm.create(room: try txn.intern(room), in: &txn) }
        }
        let store = try await unit.storeIdentity()
        let watermark = try await unit.binding().watermark
        let seeded = try marker.content(store.text, watermark.value).map(MarkerText.copy) ?? .absent
        unit.marker.set(seeded)
        guard case .bootSessionChanged(let change) = try await unit.acquire(in: try GateUnit.boot(0x09)) else {
            Issue.record("the acquisition did not see a boot-session change")
            return
        }

        // Act
        let outcome = try await unit.runEngine(until: try #require(change.confirmation.intent))

        // Assert
        let gate = try await unit.binding().gate
        #expect(watermark.value == 2)
        switch marker.expected {
        case .confirmed(let puts):
            #expect(outcome == .removed || outcome == .succeeded)
            #expect(gate == .confirmed)
            #expect(unit.marker.puts == puts)
            #expect(unit.retirements.reasons.isEmpty)
            guard case .present(let content) = unit.marker.document else {
                Issue.record("no marker after confirmation")
                return
            }
            #expect(content["store_id"] == .string(store.text))
            #expect(content["watermark"] == .number(JSONNumber(Int64(2))))
            #expect(content["v"] == .number(JSONNumber(Int64(1))))
            if case .present(let before) = seeded, before["kept"] != nil {
                #expect(content["kept"] == .bool(true))
            }
        case .retired(let reason):
            #expect(outcome == .failed(.preconditionFailed))
            #expect(gate == .pending)
            #expect(unit.marker.puts == 0)
            #expect(unit.retirements.reasons == [reason])
            #expect(unit.marker.document == seeded)
        }
    }

    /// A marker another writer overwrites right after our write (with this store at a lower watermark) fails
    /// the read-back, is merged again onto the copy the read-back returned and written a second time; the gate
    /// is confirmed only once the marker holds.
    @Test func overwrittenMarkerIsMergedAgainUntilItHolds() async throws {
        // Arrange
        let unit = try await GateUnit.make()
        let room = try RoomId("!a:fabric.test")
        try await unit.write { txn throws(StoreFailure) in _ = try OutboundMegolm.create(room: try txn.intern(room), in: &txn) }
        let store = try await unit.storeIdentity()
        unit.marker.overwriteAfterNextPut(with: try MarkerText.copy(#"{"store_id":"\#(store.text)","watermark":0,"v":1}"#))
        guard case .bootSessionChanged(let change) = try await unit.acquire(in: try GateUnit.boot(0x07)) else {
            Issue.record("the acquisition did not see a boot-session change")
            return
        }

        // Act
        let outcome = try await unit.runEngine(until: try #require(change.confirmation.intent))

        // Assert
        #expect(outcome == .removed || outcome == .succeeded)
        #expect(unit.marker.puts == 2)
        #expect(unit.marker.gets == 3)
        #expect(try await unit.binding().gate == .confirmed)
        guard case .present(let content) = unit.marker.document else {
            Issue.record("no marker after confirmation")
            return
        }
        #expect(content["watermark"] == .number(JSONNumber(Int64(1))))
    }
}

/// The gate half of the outbound readiness wait (EI 1.7).
@Suite(.scratchDirectory)
struct IdentityGateObserverTests {
    /// While the gate is pending a wait does not end by itself: cancelling the waiting task ends it as
    /// `ended`. Once the gate is confirmed, a wait returns `confirmed`.
    @Test func waitEndsOnlyWithConfirmationOrCancellation() async throws {
        // Arrange
        let unit = try await GateUnit.make()
        _ = try await unit.acquire(in: try GateUnit.boot(0x04))
        let observer = IdentityGateObserver(readers: try unit.fixture.readers(), feed: unit.feed, time: ManualTimeSource().timeSource)

        // Act
        let pendingWait = Task { await observer.awaitConfirmed() }
        pendingWait.cancel()
        let cancelled = await pendingWait.value
        let confirmedWait = Task { await observer.awaitConfirmed() }
        try await unit.write { txn throws(StoreFailure) in try IdentityBindingStore.confirmGate(in: &txn) }
        let confirmed = await confirmedWait.value

        // Assert
        #expect(cancelled == .ended)
        #expect(confirmed == .confirmed)
    }

    /// The gate is confirmed, and the commit that confirmed it (marking `trust`) is published, while the wait's first
    /// read is still answering `pending`. The wait reads again and returns `confirmed`: each round subscribes to the
    /// feed before it reads. A round that read first and subscribed after would hear nothing of that commit and wait
    /// for the next `trust` commit, which, the gate being confirmed for the boot session, may never come; the test's
    /// cancellation after settling then ends it as `ended`.
    @Test func aConfirmationCommittedDuringAPendingReadEndsTheWait() async throws {
        // Arrange
        let time = ManualTimeSource()
        let feed = ChangeFeed()
        let gate = ConfirmedDuringFirstRead(
            feed: feed,
            confirmation: CommitRecord(
                commitSeq: try CommitSeq(1), generation: try OwnershipGeneration(1), origin: .otherProcess, changes: DirtySet([.trust: [.account]])))
        let observer = IdentityGateObserver(feed: feed, time: time.timeSource) { () async throws(StoreFailure) -> IdentityGateState in
            gate.read()
        }

        // Act
        let waiting = time.activity.root("test.gateWait") { await observer.awaitConfirmed() }
        await time.settle()
        waiting.cancel()
        let answer = await waiting.value

        // Assert
        #expect(answer == .confirmed)
        #expect(gate.reads == 2)
    }
}

/// An identity gate whose first read answers `pending` after it has marked the gate confirmed and published the
/// confirming commit on the feed; every later read answers `confirmed`.
private final class ConfirmedDuringFirstRead: Sendable {
    /// The feed the confirming commit is published on.
    private let feed: ChangeFeed
    /// The commit that confirms the gate.
    private let confirmation: CommitRecord
    /// The reads so far.
    private let count = Mutex(0)

    /// A gate publishing `confirmation` on `feed` during its first read.
    init(feed: ChangeFeed, confirmation: CommitRecord) {
        self.feed = feed
        self.confirmation = confirmation
    }

    /// The reads so far.
    var reads: Int {
        count.withLock { $0 }
    }

    /// `pending` the first time, after the confirming commit is published; `confirmed` after.
    func read() -> IdentityGateState {
        let reads = count.withLock { reads -> Int in
            reads += 1
            return reads
        }
        guard reads == 1 else {
            return .confirmed
        }
        feed.publish(confirmation)
        return .pending
    }
}
