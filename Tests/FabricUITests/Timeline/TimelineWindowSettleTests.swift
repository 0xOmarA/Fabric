import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
@testable import FabricUI
import Foundation
import Synchronization
import Testing

/// The rig's own waits, in a forced order: `TimelineWindow.settle` returns only once a read the window must make has
/// landed. Each test holds that read busy inside its read job (as a slow disk holds it) until a `settle` says it waits
/// for the window's work (`whileBusy`, which `untilQuiet()` calls when it finds work busy, right before it waits): the
/// read goes on only while a `settle` waits for it, and a `settle` that does not wait returns with the read still held.
/// Tonight's three merge checks failed on tests that read before such a read landed (2026-11-17).
@MainActor
@Suite(.scratchDirectory)
struct TimelineWindowSettleTests {
    static let room = try! RoomId("!settle:example.org")

    /// The room's rules are read by their own model after the window opens. Held until `settle` waits for them, they land
    /// before `settle` returns, and the rows are configured with them.
    @Test func settleWaitsForTheRoomsRulesRead() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Settle", members: [ListsStore.alice])
        try await store.sync(TimelineWorkTests.messages(20, in: Self.room))
        let reader = HoldNextRead<RoomCapabilities>(store.readers)
        let window = TimelineWindow(store: store, reader: reader)
        let model = window.model(of: Self.room)
        var order: [String] = []
        window.whileBusy = { reader.settleWaits() }

        // Act
        window.timeline.show(model, history: window.pagination)
        window.frames.refresh()
        await reader.untilHeld()
        order.append("held")
        _ = await window.settle(model)
        order.append("settle returned")
        let rulesRead = window.timeline.roomRulesRead
        let wentOn = reader.wentOnWhileSettleWaited
        reader.release()
        window.close()
        await store.release()

        // Assert
        #expect(order == ["held", "settle returned"])
        #expect(wentOn, "the rules read went on without a settle waiting for it")
        #expect(rulesRead, "the rows were not configured with the room's rules when settle returned")
    }

    /// A message committed after the window settled, in both of the moments a settle could stop at: the commit is
    /// published while the main actor is held, so the window's listener has not taken it when `settle` starts (the wake
    /// waits behind the test on the main actor); and the read the commit then asks of the rows query is held until
    /// `settle` waits for it. The message shows before `settle` returns.
    @Test func settleWaitsForACommitTheWindowHasNotTakenYet() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Settle", members: [ListsStore.alice])
        try await store.sync(TimelineWorkTests.messages(20, in: Self.room))
        let reader = HoldNextRead<TimelinePage>(store.readers, armed: false)
        let window = TimelineWindow(store: store, reader: reader)
        let model = await window.show(Self.room)
        let late = TimelineRowID.item(.event(try EventId("$late")))
        var order: [String] = []
        window.whileBusy = { reader.settleWaits() }
        let drainedBefore = model.statistics.recordsDrained

        // Act
        reader.arm()
        let commit = CommitOffTheMainActor()
        let message = ListsMessage("$late", in: Self.room, from: ListsStore.alice, body: "late", at: 1_700_002_000_000)
        Task.detached {
            do {
                try await store.sync([message])
                commit.ended(nil)
            } catch {
                commit.ended(String(describing: error))
            }
        }
        let failure = commit.blockUntilPublished()
        order.append("committed")
        _ = await window.settle(model)
        order.append("settle returned")
        let newest = window.timeline.displayed.last?.id
        let drainedAfter = model.statistics.recordsDrained
        let wentOn = reader.wentOnWhileSettleWaited
        reader.release()
        window.close()
        await store.release()

        // Assert
        #expect(failure == nil, "the commit failed: \(failure ?? "")")
        #expect(order == ["committed", "settle returned"])
        #expect(wentOn, "the read the commit asked for went on without a settle waiting for it")
        #expect(drainedAfter > drainedBefore, "the window's query had not taken the commit when settle returned")
        #expect(newest == late, "the newest row when settle returned: \(String(describing: newest))")
    }
}

/// The store's readers, holding the next read whose result is `Held` (a room's rules, a page of the timeline) inside its
/// read job, as a slow disk would: the job stays busy, so a window's `settle` must wait for it. The read goes on once a
/// `settle` says it waits (`settleWaits()`): at once when it arrives after that, or at that moment when it was already
/// held. Reads of other kinds, and every read once the hold is used, pass at once.
final class HoldNextRead<Held>: SnapshotReading {
    /// The real readers.
    private let pool: ReaderPool
    /// Whether the next read of `Held` is held, the read held, whether a settle waits, and the test waiting.
    private let state: Mutex<HoldState>

    /// Readers in front of `pool` that hold the next read of `Held` when `armed`.
    init(_ pool: ReaderPool, armed: Bool = true) {
        self.pool = pool
        state = Mutex(HoldState(armed: armed))
    }

    /// Holds the next read of `Held` from now on.
    func arm() {
        state.withLock { $0.armed = true }
    }

    /// Whether the held read went on because a settle waited for it.
    var wentOnWhileSettleWaited: Bool {
        state.withLock { $0.wentOnWhileSettleWaited }
    }

    /// A settle waits for the window's work: the held read goes on, and a later one is not held.
    func settleWaits() {
        let held = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.settleWaits = true
            defer { state.held = nil }
            if state.held != nil {
                state.wentOnWhileSettleWaited = true
            }
            return state.held
        }
        held?.resume()
    }

    /// Lets a read still held go on (the end of a test whose settle never waited).
    func release() {
        let held = state.withLock { state in
            defer { state.held = nil }
            return state.held
        }
        held?.resume()
    }

    /// Returns once a read is held (at once when one is).
    func untilHeld() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let holding = state.withLock { state -> Bool in
                if state.held == nil {
                    state.waiter = continuation
                }
                return state.held != nil
            }
            if holding {
                continuation.resume()
            }
        }
    }

    /// Holds the read when it is the next one of `Held` and no settle waits, then reads through the pool.
    func read<Value: Sendable>(
        _ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Versioned<Value> {
        if Value.self == Held.self {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let (hold, waiter) = state.withLock { state -> (Bool, CheckedContinuation<Void, Never>?) in
                    guard state.armed else {
                        return (false, nil)
                    }
                    state.armed = false
                    guard !state.settleWaits else {
                        state.wentOnWhileSettleWaited = true
                        return (false, nil)
                    }
                    state.held = continuation
                    defer { state.waiter = nil }
                    return (true, state.waiter)
                }
                waiter?.resume()
                if !hold {
                    continuation.resume()
                }
            }
        }
        return try await pool.read(body)
    }
}

/// A commit made off the main actor while the main thread waits for it: the main actor runs nothing until the commit is
/// published, so whatever the commit woke on the main actor (a window's listener) runs only after the test's next
/// suspension. The wait is a short block of the main thread, bounded by one commit to a local store.
final class CommitOffTheMainActor: Sendable {
    /// Signalled when the commit ended.
    private let done = DispatchSemaphore(value: 0)
    /// The commit's failure, if it failed.
    private let failure = Mutex<String?>(nil)

    /// Records how the commit ended and lets the main thread go on.
    func ended(_ failure: String?) {
        self.failure.withLock { $0 = failure }
        done.signal()
    }

    /// Blocks the calling thread until the commit ended; its failure, if any.
    func blockUntilPublished() -> String? {
        done.wait()
        return failure.withLock { $0 }
    }
}

/// A hold's state.
private struct HoldState {
    /// Whether the next read of the held kind waits.
    var armed: Bool
    /// The read waiting.
    var held: CheckedContinuation<Void, Never>?
    /// Whether a settle said it waits for the window's work.
    var settleWaits = false
    /// Whether the held read went on because a settle waited.
    var wentOnWhileSettleWaited = false
    /// The test waiting for a read to be held.
    var waiter: CheckedContinuation<Void, Never>?
}
