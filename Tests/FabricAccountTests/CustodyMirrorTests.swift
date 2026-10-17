import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The owner's lease-scoped Keychain mirror of the custody watermark (EI 1.7, DC 12.2, attack R3-INTEGRITY-11).
@Suite(.serialized, .scratchDirectory)
struct CustodyMirrorTests {
    /// While the keychain refuses the mirror write, an outbound remote step that awaits `ensure(atLeast:)` is
    /// held in a readiness wait: its request is not issued, `state` and `stateChanges()` show
    /// `unavailable(interactionRequired)` (the send shows `waiting(.custodyMirrorWritable)`), nothing is written
    /// to the item or the store, and no retry happens until an event; on session unlock the next write lands,
    /// the step resumes by itself and issues its request once, and the state is `writable` again.
    @Test func mirrorWriteFailureHoldsOutboundRemoteStepVisibly() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        guard case .usable(let identity) = await fixture.custody.check(fixture.account, deadline: .launch) else {
            Issue.record("the fixture store is not usable")
            return
        }
        let writer = try await fixture.writer()
        let mirror = CustodyMirror(
            lease: writer, identity: identity, watermarks: StoreWatermarkSource(readers: try fixture.readers()),
            maintainer: fixture.custodian.maintainer)
        var changes = mirror.stateChanges().makeAsyncIterator()
        let committed = CustodyWatermark(try await CustodyFixture.advanceWatermark(writer))
        let step = RemoteStepProbe()
        fixture.keychain.failEveryCall(with: .interactionNotAllowed)

        // Act
        let transmit = Task { await step.run(behind: mirror, at: committed) }
        let firstChange = await changes.next()
        let stateWhileHeld = await mirror.state
        let digestWhileHeld = try fixture.storeDigest()
        let updatesWhileHeld = fixture.keychain.counts.updates
        let readsWhileHeld = fixture.keychain.counts.reads
        try await Task.sleep(for: .milliseconds(200))
        let readsAfterPause = fixture.keychain.counts.reads
        let issuedWhileHeld = step.issued
        fixture.keychain.answerNormally()
        await mirror.retry(after: .sessionUnlocked)
        let outcome = await transmit.value
        let secondChange = await changes.next()
        await mirror.finish()
        await writer.release()

        // Assert
        #expect(firstChange == .unavailable(.interactionRequired))
        #expect(stateWhileHeld == .unavailable(.interactionRequired))
        #expect(issuedWhileHeld == 0)
        #expect(updatesWhileHeld == 0)
        #expect(readsAfterPause == readsWhileHeld)
        try #expect(digestWhileHeld == fixture.storeDigest())
        #expect(outcome == .mirrored(committed))
        #expect(step.issued == 1)
        #expect(secondChange == .writable)
        #expect(await mirror.state == .writable)
        #expect(fixture.keychainWatermark == 1)
    }

    /// Outputs committed together share one Keychain write: ten remote steps awaiting watermarks 1 to 5 while
    /// the first write is in flight all resume after a single update that records the newest committed value.
    @Test func concurrentOutputsShareOneMirrorWrite() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        guard case .usable(let identity) = await fixture.custody.check(fixture.account, deadline: .launch) else {
            Issue.record("the fixture store is not usable")
            return
        }
        let writer = try await fixture.writer()
        for _ in 0..<5 {
            try await CustodyFixture.advanceWatermark(writer)
        }
        let mirror = CustodyMirror(
            lease: writer, identity: identity, watermarks: StoreWatermarkSource(readers: try fixture.readers()),
            maintainer: fixture.custodian.maintainer)
        let release = DispatchSemaphore(value: 0)
        fixture.keychain.blockReads(until: release)

        // Act
        let outcomes = await withTaskGroup(of: MirrorWait.self) { group in
            for index in 0..<10 {
                group.addTask { await mirror.ensure(atLeast: CustodyWatermark(UInt64(index % 5 + 1))) }
            }
            try? await Task.sleep(for: .milliseconds(100))
            release.signal()
            return await group.reduce(into: [MirrorWait]()) { $0.append($1) }
        }
        await mirror.finish()
        await writer.release()

        // Assert
        #expect(outcomes.count == 10)
        #expect(outcomes.allSatisfy { $0 == .mirrored(CustodyWatermark(5)) }, "\(outcomes)")
        #expect(fixture.keychain.counts.updates == 1)
        #expect(fixture.keychainWatermark == 5)
    }

    /// The post-commit hook writes the mirror right after a commit that advanced the watermark, so a later
    /// remote step finds it written and waits for no Keychain call; after `finish()` a waiting step returns
    /// `leaseEnded` and issues nothing.
    @Test func postCommitHookMirrorsAheadOfTheRemoteStepAndFinishEndsWaits() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        guard case .usable(let identity) = await fixture.custody.check(fixture.account, deadline: .launch) else {
            Issue.record("the fixture store is not usable")
            return
        }
        let feed = ChangeFeed()
        let writer = try await fixture.writer(feed: feed)
        let mirror = CustodyMirror(
            lease: writer, identity: identity, watermarks: StoreWatermarkSource(readers: try fixture.readers()),
            maintainer: fixture.custodian.maintainer)
        let hook = Task { await mirror.follow(feed) }

        // Act
        let committed = CustodyWatermark(try await CustodyFixture.advanceWatermark(writer))
        try await Eventually.holds { fixture.keychainWatermark == 1 }
        let updatesBeforeStep = fixture.keychain.counts.updates
        let ready = await mirror.ensure(atLeast: committed)
        let updatesAfterStep = fixture.keychain.counts.updates
        fixture.keychain.failEveryCall(with: .interactionNotAllowed)
        let next = CustodyWatermark(try await CustodyFixture.advanceWatermark(writer))
        let held = Task { await mirror.ensure(atLeast: next) }
        try await Eventually.holds { await mirror.state == .unavailable(.interactionRequired) }
        await mirror.finish()
        let ended = await held.value
        hook.cancel()
        await writer.release()

        // Assert
        #expect(ready == .mirrored(committed))
        #expect(updatesBeforeStep == 1)
        #expect(updatesAfterStep == 1)
        #expect(ended == .leaseEnded)
        #expect(fixture.keychainWatermark == 1)
    }

    /// A mirror write abandoned because its task was cancelled says nothing about the keychain: the cancelled
    /// caller gets `cancelled`, the state stays `writable` (no stand-in `unavailable` reason reaches health or
    /// logs), and another caller waiting for the same watermark starts the next write and gets it mirrored.
    @Test func cancelledMirrorWriteKeepsStateAndNextWaiterWrites() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        guard case .usable(let identity) = await fixture.custody.check(fixture.account, deadline: .launch) else {
            Issue.record("the fixture store is not usable")
            return
        }
        let writer = try await fixture.writer()
        let mirror = CustodyMirror(
            lease: writer, identity: identity, watermarks: StoreWatermarkSource(readers: try fixture.readers()),
            maintainer: fixture.custodian.maintainer)
        let committed = CustodyWatermark(try await CustodyFixture.advanceWatermark(writer))
        let readsBefore = fixture.keychain.counts.reads
        let release = DispatchSemaphore(value: 0)
        let step = RemoteStepProbe()
        fixture.keychain.blockReads(until: release)

        // Act
        let abandoned = Task { await mirror.ensure(atLeast: committed) }
        try await Eventually.holds { fixture.keychain.counts.reads == readsBefore + 1 }
        let follower = Task { await step.run(behind: mirror, at: committed) }
        abandoned.cancel()
        let abandonedOutcome = await abandoned.value
        let stateAfterCancel = await mirror.state
        release.signal()
        try await Eventually.holds { step.issued == 1 }
        let followerOutcome = await follower.value
        await mirror.finish()
        await writer.release()

        // Assert
        #expect(abandonedOutcome == .cancelled)
        #expect(stateAfterCancel == .writable)
        #expect(followerOutcome == .mirrored(committed))
        #expect(await mirror.state == .writable)
        #expect(fixture.keychainWatermark == 1)
    }

    /// A mirror write whose 2 s deadline passes while the keychain still holds its update keeps running on the
    /// item's thread (a Keychain call is never cancelled); `finish()` returns only after that update landed, so
    /// the owner never closes its writer while its own write can still reach the item and the next owner never
    /// writes it at the same time (EI 1.7, backbone 3.3).
    @Test(.timeLimit(.minutes(1))) func finishWaitsForAMirrorWriteThatOutlivedItsDeadline() async throws {
        // Arrange
        let clock = ManualClock()
        let fixture = try await CustodyFixture.make(time: clock.timeSource)
        guard case .usable(let identity) = await fixture.custody.check(fixture.account, deadline: .launch) else {
            Issue.record("the fixture store is not usable")
            return
        }
        let writer = try await fixture.writer()
        let mirror = CustodyMirror(
            lease: writer, identity: identity, watermarks: StoreWatermarkSource(readers: try fixture.readers()),
            maintainer: fixture.custodian.maintainer)
        let committed = CustodyWatermark(try await CustodyFixture.advanceWatermark(writer))
        let release = DispatchSemaphore(value: 0)
        let events = TeardownLog()
        fixture.keychain.afterEveryUpdate { events.record(.updateLanded) }
        fixture.keychain.blockUpdates(until: release)

        // Act
        let held = Task { await mirror.ensure(atLeast: committed) }
        try await Eventually.holds { fixture.keychain.counts.updates == 1 }
        await clock.waitForSleepers(atLeast: 1)
        clock.advance(by: .seconds(2))
        try await Eventually.holds { await mirror.state == .unavailable(.interactionRequired) }
        let finishing = Task {
            await mirror.finish()
            events.record(.finishReturned)
        }
        await settle()
        let eventsBeforeRelease = events.entries
        release.signal()
        await finishing.value
        let heldOutcome = await held.value
        await writer.release()

        // Assert
        #expect(eventsBeforeRelease.isEmpty)
        #expect(events.entries == [.updateLanded, .finishReturned])
        #expect(heldOutcome == .leaseEnded)
        #expect(fixture.keychainWatermark == 1)
    }

    /// A mirror write still queued behind another call on the item (a read blocked on an access dialog) when
    /// its deadline passes is withdrawn by `finish()`: the lease ends without waiting for the dialog, and once
    /// the dialog is answered the withdrawn write never reads or updates the item, so nothing of this owner
    /// reaches the item after its writer closed.
    @Test(.timeLimit(.minutes(1))) func finishWithdrawsAMirrorWriteQueuedBehindABlockedRead() async throws {
        // Arrange
        let clock = ManualClock()
        let fixture = try await CustodyFixture.make(time: clock.timeSource)
        guard case .usable(let identity) = await fixture.custody.check(fixture.account, deadline: .launch) else {
            Issue.record("the fixture store is not usable")
            return
        }
        let writer = try await fixture.writer()
        let mirror = CustodyMirror(
            lease: writer, identity: identity, watermarks: StoreWatermarkSource(readers: try fixture.readers()),
            maintainer: fixture.custodian.maintainer)
        let committed = CustodyWatermark(try await CustodyFixture.advanceWatermark(writer))
        let readsBefore = fixture.keychain.counts.reads
        let release = DispatchSemaphore(value: 0)
        fixture.keychain.blockReads(until: release)

        // Act
        let dialog = Task { await fixture.custodian.readSealingItem(fixture.account, deadline: .userInitiated) }
        try await Eventually.holds { fixture.keychain.counts.reads == readsBefore + 1 }
        let held = Task { await mirror.ensure(atLeast: committed) }
        await clock.waitForSleepers(atLeast: 1)
        clock.advance(by: .seconds(2))
        try await Eventually.holds { await mirror.state == .unavailable(.interactionRequired) }
        await mirror.finish()
        let heldOutcome = await held.value
        release.signal()
        _ = await dialog.value
        fixture.keychain.answerNormally()
        let after = await fixture.custodian.readSealingItem(fixture.account, deadline: .userInitiated)
        await writer.release()

        // Assert
        #expect(heldOutcome == .leaseEnded)
        guard case .present(let item) = after else {
            Issue.record("expected the item after the dialog was answered, got \(after)")
            return
        }
        #expect(item.watermark == CustodyWatermark(0))
        #expect(fixture.keychain.counts.reads == readsBefore + 2)
        #expect(fixture.keychain.counts.updates == 0)
        #expect(fixture.keychainWatermark == 0)
    }
}

/// A remote step of an outbound crypto output: it awaits the mirror for the output's watermark and issues its
/// request only once the mirror covers it (DC 12.2).
final class RemoteStepProbe: Sendable {
    /// The requests issued.
    private let count = Mutex(0)

    /// No requests yet.
    init() {}

    /// The requests issued so far.
    var issued: Int { count.withLock { $0 } }

    /// Awaits the mirror, then issues the request if the mirror covers `watermark`.
    func run(behind mirror: CustodyMirror, at watermark: CustodyWatermark) async -> MirrorWait {
        let wait = await mirror.ensure(atLeast: watermark)
        if case .mirrored = wait {
            count.withLock { $0 += 1 }
        }
        return wait
    }
}

/// Polls a condition that another task makes true.
enum Eventually {
    /// Returns once `condition` holds, polling every 10 ms for at most 5 s.
    static func holds(_ condition: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw EventuallyError.timedOut
    }
}

/// A condition that never held.
enum EventuallyError: Error {
    /// Five seconds passed.
    case timedOut
}

/// The order in which a mirror's teardown events happened, recorded from the keychain's thread and the test.
final class TeardownLog: Sendable {
    /// The events so far.
    private let events = Mutex([TeardownEvent]())

    /// No events yet.
    init() {}

    /// The events in the order they happened.
    var entries: [TeardownEvent] { events.withLock { $0 } }

    /// Appends `event`.
    func record(_ event: TeardownEvent) {
        events.withLock { $0.append(event) }
    }
}

/// One event of a mirror's teardown.
enum TeardownEvent: Equatable {
    /// The keychain finished the mirror's update.
    case updateLanded
    /// `finish()` returned.
    case finishReturned
}
