import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The owner's lease-scoped Keychain mirror of the custody watermark (EI 1.7, DC 12.2, attack R3-INTEGRITY-11).
@Suite(.serialized, .scratchDirectory)
struct CustodyMirrorTests {
    /// While the keychain refuses the mirror write, an outbound remote step that awaits `ensure(atLeast:)` is held in
    /// a readiness wait: its request is not issued, `state` and `stateChanges()` show `unavailable(interactionRequired)`,
    /// nothing is written to the item or the store, and no retry happens until an event, not even a minute later on the
    /// custodian's clock (no timer is left behind). On session unlock the next write lands, the step resumes by itself
    /// and issues its request once, and the state is `writable` again.
    @Test func aLockedItemHoldsTheRemoteStepUnissuedUntilTheUnlockRetryMirrorsIt() async throws {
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
        let clock = fixture.keychainClock
        fixture.keychain.failEveryCall(with: .interactionNotAllowed)
        let transmit = clock.activity.root("test.remote.step") { await step.run(behind: mirror, at: committed) }
        let firstChange = await changes.next()
        await clock.settle()
        let stateWhileHeld = await mirror.state
        let digestWhileHeld = try fixture.storeDigest()
        let updatesWhileHeld = fixture.keychain.counts.updates
        let readsWhileHeld = fixture.keychain.counts.reads
        let sleepersWhileHeld = clock.sleeperCount
        await clock.advance(by: .seconds(60))
        let readsAMinuteLater = fixture.keychain.counts.reads
        let issuedWhileHeld = step.issued

        // Act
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
        #expect(sleepersWhileHeld == 0)
        #expect(readsAMinuteLater == readsWhileHeld)
        try #expect(digestWhileHeld == fixture.storeDigest())
        #expect(outcome == .mirrored(committed))
        #expect(step.issued == 1)
        #expect(secondChange == .writable)
        #expect(await mirror.state == .writable)
        #expect(fixture.keychainWatermark == 1)
    }

    /// Outputs committed together share one Keychain write: ten remote steps awaiting watermarks 1 to 5 while
    /// the first write is in flight (all ten parked once the custodian settled, with one read at the keychain) all
    /// resume after a single update that records the newest committed value.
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
        let readsBefore = fixture.keychain.counts.reads
        let release = DispatchSemaphore(value: 0)
        fixture.keychain.blockReads(until: release)
        let steps = (0..<10).map { index in
            fixture.keychainClock.activity.root("test.step.\(index)") {
                await mirror.ensure(atLeast: CustodyWatermark(UInt64(index % 5 + 1)))
            }
        }
        await fixture.keychain.waitForReads(atLeast: readsBefore + 1)
        await fixture.keychainClock.settle()
        let readsWhileInFlight = fixture.keychain.counts.reads - readsBefore

        // Act
        release.signal()
        var outcomes: [MirrorWait] = []
        for step in steps {
            outcomes.append(await step.value)
        }
        await mirror.finish()
        await writer.release()

        // Assert
        #expect(readsWhileInFlight == 1)
        #expect(outcomes.count == 10)
        #expect(outcomes.allSatisfy { $0 == .mirrored(CustodyWatermark(5)) }, "\(outcomes)")
        #expect(fixture.keychain.counts.updates == 1)
        #expect(fixture.keychainWatermark == 5)
    }

    /// The post-commit hook as the owner wires it (`follow(_:)` over a subscription to the writer's change feed taken
    /// before the hook's task starts, OwnerParts) writes the
    /// mirror right after a commit that advanced the watermark, so a later remote step finds it written and waits for
    /// no Keychain call; a commit while the keychain is locked turns the mirror unavailable, and a step waiting for that
    /// commit's watermark returns `leaseEnded` after `finish()` and issues nothing. The hook runs as a tracked task of
    /// the manual time source, so `idle()` after a commit returns once the hook handled it and the custodian's Keychain
    /// call answered; the clocks never move, so every write ends with the keychain's own answer.
    @Test func aCommitOnTheFeedIsMirroredBeforeTheRemoteStepAndFinishEndsAStepWaitingOnALockedItem() async throws {
        // Arrange
        let time = ManualTimeSource()
        let fixture = try await CustodyFixture.make(keychainClock: time)
        guard case .usable(let identity) = await fixture.custody.check(fixture.account, deadline: .launch) else {
            Issue.record("the fixture store is not usable")
            return
        }
        let feed = ChangeFeed()
        let writer = try await fixture.writer(feed: feed)
        let mirror = CustodyMirror(
            lease: writer, identity: identity, watermarks: StoreWatermarkSource(readers: try fixture.readers()),
            maintainer: fixture.custodian.maintainer)
        let commits = feed.subscribeToEveryCommit()
        let hook = time.activity.root("test.mirror.follow") { await mirror.follow(commits) }
        _ = await time.activity.idle()

        // Act
        let committed = CustodyWatermark(try await CustodyFixture.advanceWatermark(writer))
        _ = await time.activity.idle()
        let mirroredByTheHook = fixture.keychainWatermark
        let updatesBeforeStep = fixture.keychain.counts.updates
        let ready = await mirror.ensure(atLeast: committed)
        let updatesAfterStep = fixture.keychain.counts.updates
        fixture.keychain.failEveryCall(with: .interactionNotAllowed)
        let next = CustodyWatermark(try await CustodyFixture.advanceWatermark(writer))
        _ = await time.activity.idle()
        let stateAfterTheLockedWrite = await mirror.state
        let held = Task { await mirror.ensure(atLeast: next) }
        await mirror.finish()
        let ended = await held.value
        hook.cancel()
        await hook.value
        await writer.release()

        // Assert
        #expect(mirroredByTheHook == 1)
        #expect(ready == .mirrored(committed))
        #expect(updatesBeforeStep == 1)
        #expect(updatesAfterStep == 1)
        #expect(stateAfterTheLockedWrite == .unavailable(.interactionRequired))
        #expect(ended == .leaseEnded)
        #expect(fixture.keychainWatermark == 1)
    }

    /// A mirror write abandoned because its task was cancelled says nothing about the keychain: the cancelled
    /// caller gets `cancelled`, the state stays `writable` (no stand-in `unavailable` reason reaches health or
    /// logs), and another caller waiting for the same watermark starts the next write and gets it mirrored once the
    /// keychain answers (read when the custodian is idle: nothing parked, no Keychain call outstanding).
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
        let activity = fixture.keychainClock.activity
        let abandoned = activity.root("test.abandoned") { await mirror.ensure(atLeast: committed) }
        await fixture.keychain.waitForReads(atLeast: readsBefore + 1)
        let follower = activity.root("test.follower") { await step.run(behind: mirror, at: committed) }
        await fixture.keychainClock.settle()

        // Act
        abandoned.cancel()
        let abandonedOutcome = await abandoned.value
        let stateAfterCancel = await mirror.state
        let issuedBeforeTheAnswer = step.issued
        release.signal()
        _ = await activity.idle()
        let issuedAfterTheAnswer = step.issued
        let stateAfterTheAnswer = await mirror.state
        await mirror.finish()
        let followerOutcome = await follower.value
        await writer.release()

        // Assert
        #expect(abandonedOutcome == .cancelled)
        #expect(stateAfterCancel == .writable)
        #expect(issuedBeforeTheAnswer == 0)
        #expect(issuedAfterTheAnswer == 1)
        #expect(stateAfterTheAnswer == .writable)
        #expect(followerOutcome == .mirrored(committed))
        #expect(fixture.keychainWatermark == 1)
    }

    /// A mirror write whose 2 s deadline passes while the keychain still holds its update keeps running on the
    /// item's thread (a Keychain call is never cancelled); `finish()` returns only after that update landed, so
    /// the owner never closes its writer while its own write can still reach the item and the next owner never
    /// writes it at the same time (EI 1.7, backbone 3.3).
    @Test func finishWaitsForAMirrorWriteThatOutlivedItsDeadline() async throws {
        // Arrange
        let time = ManualTimeSource()
        let fixture = try await CustodyFixture.make(keychainClock: time)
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

        let held = time.activity.root("test.held") { await mirror.ensure(atLeast: committed) }
        await fixture.keychain.waitForUpdates(atLeast: 1)
        await time.continuous.sleepers(atLeast: 1)

        // Act
        let deadline = time.nextDeadline
        await time.advance(by: .seconds(2))
        let stateAfterTheDeadline = await mirror.state
        let finishing = time.activity.root("test.finish") {
            await mirror.finish()
            events.record(.finishReturned)
        }
        await time.settle()
        let eventsBeforeRelease = events.entries
        release.signal()
        await finishing.value
        let heldOutcome = await held.value
        await writer.release()

        // Assert
        #expect(deadline?.after == .seconds(2))
        #expect(stateAfterTheDeadline == .unavailable(.interactionRequired))
        #expect(eventsBeforeRelease.isEmpty)
        #expect(events.entries == [.updateLanded, .finishReturned])
        #expect(heldOutcome == .leaseEnded)
        #expect(fixture.keychainWatermark == 1)
    }

    /// A mirror write still queued behind another call on the item (a read blocked on an access dialog) when
    /// its deadline passes is withdrawn by `finish()`: the lease ends without waiting for the dialog, and once
    /// the dialog is answered the withdrawn write never reads or updates the item, so nothing of this owner
    /// reaches the item after its writer closed.
    @Test func finishWithdrawsAMirrorWriteQueuedBehindABlockedRead() async throws {
        // Arrange
        let time = ManualTimeSource()
        let fixture = try await CustodyFixture.make(keychainClock: time)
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

        let dialog = time.activity.root("test.dialog") {
            await fixture.custodian.readSealingItem(fixture.account, deadline: .userInitiated)
        }
        await fixture.keychain.waitForReads(atLeast: readsBefore + 1)
        let held = time.activity.root("test.held") { await mirror.ensure(atLeast: committed) }
        await time.continuous.sleepers(atLeast: 1)

        // Act
        let deadline = time.nextDeadline
        await time.advance(by: .seconds(2))
        let stateAfterTheDeadline = await mirror.state
        await mirror.finish()
        let heldOutcome = await held.value
        release.signal()
        _ = await dialog.value
        fixture.keychain.answerNormally()
        let after = await fixture.custodian.readSealingItem(fixture.account, deadline: .userInitiated)
        await writer.release()

        // Assert
        #expect(deadline?.after == .seconds(2))
        #expect(stateAfterTheDeadline == .unavailable(.interactionRequired))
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
