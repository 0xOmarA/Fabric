import FabricCore
import Synchronization
import Testing

/// `Activity` (backbone 3.7, CR-W13-19): the busy count of tracked tasks never reads zero while a wake is in flight,
/// tracked waits park only once registered, and tracked groups hand a finished child's count to a waiting parent. Every
/// check is a count read after `quiescent()` or after the tasks ended: no test reads or waits on real time.
struct ActivityTests {
    /// A root that parks at a wait is idle until the wait ends and leaves the ledger when its operation returns; the
    /// busy count fell to zero exactly at the park and at the end.
    @Test func rootIsIdleWhileParkedAndLeavesTheLedgerWhenItEnds() async {
        // Arrange
        let activity = Activity.tracked()
        let signal = WakeSignal()
        let root = activity.root("loop") { await signal.wait(since: 0) }
        await activity.quiescent()
        let parked = activity.snapshot

        // Act
        signal.notify()
        await root.value

        // Assert
        #expect(parked?.busy == 0)
        #expect(parked?.parked == ["loop"])
        #expect(parked?.quiescences == 1)
        let ended = activity.snapshot
        #expect(ended?.live == 0)
        #expect(ended?.quiescences == 2)
        #expect(ended?.imbalances == 0)
        #expect(signal.waiterCount == 0)
    }

    /// `Activity.current` is the calling task's activity: inside a tracked root it reads the root's own ledger, which
    /// names the root as the one busy task, and outside every tracked task it is untracked and counts nothing.
    @Test func currentIsTheTrackedCallersOwnLedgerAndUntrackedElsewhere() async {
        // Arrange
        let activity = Activity.tracked()
        let inside = TimeRecorder<ActivitySnapshot?>(nil)

        // Act
        let root = activity.root("caller") { inside.update { $0 = Activity.current.snapshot } }
        await root.value
        let outside = Activity.current.snapshot

        // Assert
        #expect(inside.value?.running == ["caller"])
        #expect(inside.value?.live == 1)
        #expect(outside == nil)
    }

    /// A waiter whose generation already moved returns without parking, so the busy count reaches zero only once, when
    /// the root ends: a wait that let go of its count before registering would show a second quiescence.
    @Test func waiterWhoseGenerationAlreadyMovedNeverReachesASpuriousZero() async {
        // Arrange
        let activity = Activity.tracked()
        let signal = WakeSignal()
        signal.notify()

        // Act
        let root = activity.root("stale") { await signal.wait(since: 0) }
        await root.value

        // Assert
        let ended = activity.snapshot
        #expect(ended?.quiescences == 1)
        #expect(ended?.imbalances == 0)
        #expect(ended?.live == 0)
    }

    /// `notify()` counts the woken task busy before resuming it, so a `quiescent()` that follows the notify returns
    /// only after the task did its work and parked again.
    @Test func wakeCountsTheWokenTaskUntilItParksAgain() async {
        // Arrange
        let activity = Activity.tracked()
        let signal = WakeSignal()
        let passes = TimeRecorder(0)
        let root = activity.root("loop") {
            await signal.wait(since: 0)
            passes.update { $0 += 1 }
            await signal.wait(since: 1)
        }
        await activity.quiescent()

        // Act
        signal.notify()
        await activity.quiescent()

        // Assert
        #expect(passes.value == 1)
        let second = activity.snapshot
        #expect(second?.quiescences == 2)
        #expect(second?.parked == ["loop"])
        signal.notify()
        await root.value
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// Cancelling a parked waiter counts it busy before resuming it: the root ends with a balanced ledger and leaves no
    /// waiter on the signal.
    @Test func cancelledWaiterIsCountedBeforeItResumes() async {
        // Arrange
        let activity = Activity.tracked()
        let signal = WakeSignal()
        let root = activity.root("loop") { await signal.wait(since: 0) }
        await activity.quiescent()

        // Act
        root.cancel()
        await root.value

        // Assert
        let ended = activity.snapshot
        #expect(ended?.quiescences == 2)
        #expect(ended?.imbalances == 0)
        #expect(ended?.live == 0)
        #expect(signal.waiterCount == 0)
    }

    /// A task on a raw continuation stays busy (it has not reached a declared wait), and a cancelled `quiescent()`
    /// returns without the count reaching zero.
    @Test func rawWaitStaysBusyAndACancelledQuiescenceWaitReturns() async {
        // Arrange
        let activity = Activity.tracked()
        let gate = RawGate()
        let root = activity.root("raw") { await gate.hold() }
        let waiter = Task { await activity.quiescent() }

        // Act
        waiter.cancel()
        await waiter.value

        // Assert
        let held = activity.snapshot
        #expect(held?.busy == 1)
        #expect(held?.running == ["raw"])
        #expect(held?.quiescences == 0)
        gate.open()
        await root.value
        #expect(activity.snapshot?.quiescences == 1)
    }

    /// An untracked root started by a tracked task clears the mark it would inherit: its waits never park the slot of the
    /// task that created it.
    @Test func untrackedRootStartedByATrackedTaskNeverParksItsCreator() async {
        // Arrange
        let activity = Activity.tracked()
        let inner = WakeSignal()
        let outer = WakeSignal()
        let root = activity.root("outer") {
            let untracked = Activity.untracked.root("inner") { await inner.wait(since: 0) }
            await outer.wait(since: 0)
            return untracked
        }
        await activity.quiescent()

        // Act
        outer.notify()
        let untracked = await root.value
        inner.notify()
        await untracked.value

        // Assert
        let ended = activity.snapshot
        #expect(ended?.imbalances == 0)
        #expect(ended?.quiescences == 2)
        #expect(Activity.untracked.snapshot == nil)
    }

    /// A parent awaiting `next()` with no ended child is parked; the child that ends unparks it before its own count
    /// ends, so the count reaches zero next only when the parent parks again.
    @Test func parentAwaitingNextIsParkedAndTheEndingChildHandsItsCountOver() async {
        // Arrange
        let activity = Activity.tracked()
        let childSignal = WakeSignal()
        let parentSignal = WakeSignal()
        let root = activity.root("parent") {
            await withTrackedTaskGroup(in: activity, of: Void.self) { group in
                group.addTask("child") { await childSignal.wait(since: 0) }
                _ = await group.next()
            }
            await parentSignal.wait(since: 0)
        }
        await activity.quiescent()
        let waiting = activity.snapshot

        // Act
        childSignal.notify()
        await activity.quiescent()

        // Assert
        #expect(waiting?.parked == ["parent", "child"])
        #expect(waiting?.quiescences == 1)
        let handedOver = activity.snapshot
        #expect(handedOver?.parked == ["parent"])
        #expect(handedOver?.live == 1)
        #expect(handedOver?.quiescences == 2)
        parentSignal.notify()
        await root.value
        #expect(activity.snapshot?.quiescences == 3)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// Children that ended while the parent was elsewhere stay unconsumed: the parent takes each with `next()` without
    /// parking, even while another child still runs, and parks only on the `next()` that has to wait for that child.
    @Test(arguments: [1, 3])
    func endedChildrenLeftUnconsumedAreTakenWithoutParking(children: Int) async {
        // Arrange
        let activity = Activity.tracked()
        let parentSignal = WakeSignal()
        let lateSignal = WakeSignal()
        let root = activity.root("parent") {
            await withTrackedTaskGroup(in: activity, of: Int.self) { group in
                for index in 0..<children {
                    group.addTask("child") { index }
                }
                group.addTask("late") {
                    await lateSignal.wait(since: 0)
                    return -1
                }
                await parentSignal.wait(since: 0)
                var taken: [Int] = []
                for _ in 0...children {
                    if let result = await group.next() {
                        taken.append(result)
                    }
                }
                return taken
            }
        }
        await activity.quiescent()
        let unconsumed = activity.snapshot

        // Act
        parentSignal.notify()
        await activity.quiescent()

        // Assert
        #expect(unconsumed?.parked == ["parent", "late"])
        #expect(unconsumed?.quiescences == 1)
        let waitingForLate = activity.snapshot
        #expect(waitingForLate?.parked == ["parent", "late"])
        #expect(waitingForLate?.quiescences == 2)
        lateSignal.notify()
        #expect(await root.value.sorted() == [-1] + Array(0..<children))
        #expect(activity.snapshot?.quiescences == 3)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// `next()` on a group with no child left returns `nil` without parking the parent.
    @Test func nextWithNoChildLeftReturnsNilWithoutParking() async {
        // Arrange
        let activity = Activity.tracked()

        // Act
        let root = activity.root("parent") {
            await withTrackedTaskGroup(in: activity, of: Int.self) { group in
                await group.next()
            }
        }
        let result = await root.value

        // Assert
        #expect(result == nil)
        #expect(activity.snapshot?.quiescences == 1)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// A discarding group's parent parks at the end of its scope until the last child has ended, and that child unparks
    /// it before its own count ends.
    @Test func discardingParentParksAtTheScopeEndUntilItsLastChildEnds() async {
        // Arrange
        let activity = Activity.tracked()
        let childSignal = WakeSignal()
        let parentSignal = WakeSignal()
        let root = activity.root("parent") {
            await withTrackedDiscardingTaskGroup(in: activity) { group in
                group.addTask("first") { await childSignal.wait(since: 0) }
                group.addTask("second") { await childSignal.wait(since: 0) }
            }
            await parentSignal.wait(since: 0)
        }
        await activity.quiescent()
        let waiting = activity.snapshot

        // Act
        childSignal.notify()
        await activity.quiescent()

        // Assert
        #expect(waiting?.parked == ["parent", "first", "second"])
        #expect(waiting?.quiescences == 1)
        #expect(activity.snapshot?.parked == ["parent"])
        #expect(activity.snapshot?.quiescences == 2)
        parentSignal.notify()
        await root.value
        #expect(activity.snapshot?.quiescences == 3)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// A throwing body cancels its tracked children and drains them before rethrowing its typed error; the parent is
    /// busy throughout, so the count reaches zero once, at the end.
    @Test func throwingBodyCancelsAndDrainsItsTrackedChildren() async {
        // Arrange
        let activity = Activity.tracked()
        let signal = WakeSignal()

        // Act
        let root = activity.root("parent") {
            do throws(GroupStop) {
                try await withTrackedThrowingTaskGroup(in: activity, of: Void.self) { group throws(GroupStop) in
                    group.addTask("child") { await signal.wait(since: 0) }
                    throw GroupStop.requested
                }
                return false
            } catch {
                return error == .requested
            }
        }
        let threw = await root.value

        // Assert
        #expect(threw)
        let ended = activity.snapshot
        #expect(ended?.live == 0)
        #expect(ended?.quiescences == 1)
        #expect(ended?.imbalances == 0)
        #expect(signal.waiterCount == 0)
    }

    /// The acceptance case: a tracked consumer parked on an empty `TrackedStream` leaves the activity at zero, and each
    /// `yield` counts it busy until it has handled the element and parked again.
    @Test func streamConsumerParkedWithNoElementIsIdleAndEachYieldCountsItUntilItParksAgain() async {
        // Arrange
        let activity = Activity.tracked()
        let pair = TrackedStream<Int>.makeStream()
        let handled = TimeRecorder<[Int]>([])
        let consumer = activity.root("consumer") {
            for await element in pair.stream {
                handled.update { $0.append(element) }
            }
        }
        await activity.quiescent()
        let idle = activity.snapshot

        // Act
        pair.continuation.yield(7)
        await activity.quiescent()

        // Assert
        #expect(idle?.busy == 0)
        #expect(idle?.live == 1)
        #expect(idle?.parked == ["consumer"])
        #expect(handled.value == [7])
        #expect(activity.snapshot?.quiescences == 2)
        pair.continuation.finish()
        await consumer.value
        #expect(activity.snapshot?.quiescences == 3)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// Elements buffered before the consumer reads are taken without parking, and `finish()` ends the loop after them.
    @Test func bufferedElementsAreReadWithoutParking() async {
        // Arrange
        let activity = Activity.tracked()
        let pair = TrackedStream<Int>.makeStream()
        pair.continuation.yield(1)
        pair.continuation.yield(2)
        pair.continuation.yield(3)
        pair.continuation.finish()

        // Act
        let consumer = activity.root("consumer") {
            var read: [Int] = []
            for await element in pair.stream {
                read.append(element)
            }
            return read
        }
        let read = await consumer.value

        // Assert
        #expect(read == [1, 2, 3])
        #expect(activity.snapshot?.quiescences == 1)
    }

    /// The buffering policies keep and drop as `AsyncStream`'s do, and say which element they dropped.
    @Test(arguments: [
        BufferingCase(policy: .bufferingNewest(1), yields: [.enqueued, .dropped(1), .dropped(2)], kept: [3]),
        BufferingCase(policy: .bufferingOldest(1), yields: [.enqueued, .dropped(2), .dropped(3)], kept: [1]),
        BufferingCase(policy: .bufferingNewest(0), yields: [.dropped(1), .dropped(2), .dropped(3)], kept: []),
        BufferingCase(policy: .unbounded, yields: [.enqueued, .enqueued, .enqueued], kept: [1, 2, 3]),
    ])
    func bufferingPolicyKeepsAndDropsLikeAsyncStream(scenario: BufferingCase) async {
        // Arrange
        let pair = TrackedStream<Int>.makeStream(bufferingPolicy: scenario.policy)

        // Act
        let yields = [1, 2, 3].map { pair.continuation.yield($0) }
        pair.continuation.finish()

        // Assert
        var kept: [Int] = []
        for await element in pair.stream {
            kept.append(element)
        }
        #expect(yields == scenario.yields)
        #expect(kept == scenario.kept)
        #expect(pair.continuation.yield(4) == .terminated)
    }

    /// Cancelling a parked consumer counts it busy before resuming it with `nil`, terminates the stream once with
    /// `.cancelled` and refuses later elements.
    @Test func cancelledConsumerTerminatesTheStreamOnce() async {
        // Arrange
        let activity = Activity.tracked()
        let pair = TrackedStream<Int>.makeStream()
        let endings = TimeRecorder<[TrackedStreamTermination]>([])
        pair.continuation.onTermination = { ending in endings.update { $0.append(ending) } }
        let consumer = activity.root("consumer") {
            for await _ in pair.stream {}
        }
        await activity.quiescent()

        // Act
        consumer.cancel()
        await consumer.value

        // Assert
        #expect(endings.value == [.cancelled])
        #expect(pair.continuation.yield(1) == .terminated)
        #expect(activity.snapshot?.quiescences == 2)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// Cancelling one of two parked consumers terminates the stream for both: each is counted busy before it resumes
    /// with `nil`, so both loops end and no consumer is left parked on a stream that will never yield again.
    @Test func cancellingOneOfTwoParkedConsumersEndsBoth() async {
        // Arrange
        let activity = Activity.tracked()
        let pair = TrackedStream<Int>.makeStream()
        let first = activity.root("first") { for await _ in pair.stream {} }
        let second = activity.root("second") { for await _ in pair.stream {} }
        await activity.quiescent()
        let waiting = activity.snapshot

        // Act
        first.cancel()
        await first.value
        await activity.quiescent()
        let ended = activity.snapshot
        second.cancel()
        await second.value

        // Assert
        #expect(waiting?.parked == ["first", "second"])
        #expect(ended?.live == 0)
        #expect(ended?.quiescences == 2)
        #expect(ended?.imbalances == 0)
    }

    /// Releasing every copy of the stream terminates it with `.cancelled`; `finish()` afterwards changes nothing.
    @Test func releasedStreamTerminatesWithCancelled() {
        // Arrange
        let endings = TimeRecorder<[TrackedStreamTermination]>([])
        let continuation = Self.continuationOfReleasedStream(endings)

        // Act
        continuation.finish()

        // Assert
        #expect(endings.value == [.cancelled])
        #expect(continuation.yield(1) == .terminated)
    }

    /// A resumption that comes before the task parks ends the wait without parking: the count reaches zero once.
    @Test func continuationResumedBeforeTheWaitNeverParks() async {
        // Arrange
        let activity = Activity.tracked()

        // Act
        let root = activity.root("waiter") {
            await TrackedContinuation.wait { (resumer: TrackedResumer<Int, Never>) in resumer.resume(returning: 7) }
        }
        let value = await root.value

        // Assert
        #expect(value == 7)
        #expect(activity.snapshot?.quiescences == 1)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// A continuation resumed later parks its task until then; the first resumption wins and the second is refused.
    @Test func continuationParksUntilItsFirstResumption() async {
        // Arrange
        let activity = Activity.tracked()
        let pending = TimeRecorder<TrackedResumer<Int, Never>?>(nil)
        let root = activity.root("waiter") {
            await TrackedContinuation.wait { (resumer: TrackedResumer<Int, Never>) in
                pending.update { $0 = resumer }
            }
        }
        await activity.quiescent()
        let parked = activity.snapshot
        let resumer = pending.value

        // Act
        let first = resumer?.resume(returning: 5)
        let second = resumer?.resume(returning: 6)

        // Assert
        #expect(parked?.parked == ["waiter"])
        #expect(first == true)
        #expect(second == false)
        #expect(await root.value == 5)
        #expect(activity.snapshot?.quiescences == 2)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// A continuation resumed with a typed error throws it from the wait; resumed before the wait, it never parks.
    @Test func continuationResumedWithAnErrorThrowsIt() async {
        // Arrange
        let activity = Activity.tracked()

        // Act
        let root = activity.root("waiter") {
            do throws(GroupStop) {
                _ = try await TrackedContinuation.wait { (resumer: TrackedResumer<Int, GroupStop>) in
                    resumer.resume(throwing: .requested)
                }
                return GroupStop?.none
            } catch {
                return error
            }
        }

        // Assert
        #expect(await root.value == .requested)
        #expect(activity.snapshot?.quiescences == 1)
    }

    /// A wait that ends on cancellation, parked when its task is cancelled, ends with its cancellation value: the task
    /// counts busy, ends, and the resumer its waker kept no longer ends anything (CR-W13-152).
    @Test func cancellingAParkedCancellableWaitEndsItWithItsCancellationValue() async {
        // Arrange
        let activity = Activity.tracked()
        let pending = TimeRecorder<TrackedResumer<Int, Never>?>(nil)
        let root = activity.root("waiter") {
            await TrackedContinuation.wait(endingOnCancelWith: 0) { (resumer: TrackedResumer<Int, Never>) in
                pending.update { $0 = resumer }
            }
        }
        await activity.quiescent()
        let parked = activity.snapshot

        // Act
        root.cancel()
        await activity.quiescent()
        let afterCancel = activity.snapshot
        let late = pending.value?.resume(returning: 5)
        let value = await root.value

        // Assert
        #expect(parked?.parked == ["waiter"])
        #expect(afterCancel?.live == 0)
        #expect(late == false)
        #expect(value == 0)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// A task cancelled before it waits returns the cancellation value at once: the waker never gets a resumer and the
    /// task never parks there (it parked once before, at the signal its cancellation ended) (CR-W13-152).
    @Test func cancellableWaitOfAnAlreadyCancelledTaskNeverParks() async {
        // Arrange
        let activity = Activity.tracked()
        let signal = WakeSignal()
        let pending = TimeRecorder<TrackedResumer<Int, Never>?>(nil)
        let root = activity.root("waiter") {
            await signal.wait(since: 0)
            return await TrackedContinuation.wait(endingOnCancelWith: 0) { (resumer: TrackedResumer<Int, Never>) in
                pending.update { $0 = resumer }
            }
        }
        await activity.quiescent()

        // Act
        root.cancel()
        await activity.quiescent()
        let handed = pending.value
        handed?.resume(returning: 5)
        let value = await root.value

        // Assert
        #expect(handed == nil)
        #expect(value == 0)
        #expect(activity.snapshot?.quiescences == 2)
    }

    /// A cancellable external wait names its source while it is pending, and cancelling its task ends it with the
    /// cancellation value: the task ends, and the resumer the outside source kept (a browser sheet's completion) no
    /// longer ends anything.
    @Test func cancellingACancellableExternalWaitEndsItWithItsCancellationValue() async {
        // Arrange
        let activity = Activity.tracked()
        let pending = TimeRecorder<TrackedResumer<String, Never>?>(nil)
        let root = activity.root("sheet") {
            await ExternalWait.wait(on: "ui.webAuthentication", endingOnCancelWith: "abandoned") { (resumer: TrackedResumer<String, Never>) in
                pending.update { $0 = resumer }
            }
        }
        await activity.quiescent()
        let waiting = activity.snapshot

        // Act
        root.cancel()
        await activity.quiescent()
        let late = pending.value?.resume(returning: "callback")
        let value = await root.value

        // Assert
        #expect(waiting?.external == ["ui.webAuthentication"])
        #expect(late == false)
        #expect(value == "abandoned")
        #expect(activity.snapshot?.live == 0)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// An external wait leaves its task idle and names its source while it is pending; the answer counts the task busy
    /// before resuming it and clears the source.
    @Test func externalWaitNamesItsSourceUntilItIsAnswered() async {
        // Arrange
        let activity = Activity.tracked()
        let pending = TimeRecorder<TrackedResumer<String, Never>?>(nil)
        let root = activity.root("exchange") {
            await ExternalWait.wait(on: "net.exchange") { (resumer: TrackedResumer<String, Never>) in
                pending.update { $0 = resumer }
            }
        }
        await activity.quiescent()
        let waiting = activity.snapshot

        // Act
        pending.value?.resume(returning: "200")
        let answer = await root.value

        // Assert
        #expect(waiting?.external == ["net.exchange"])
        #expect(waiting?.busy == 0)
        #expect(answer == "200")
        #expect(activity.snapshot?.external == [])
        #expect(activity.snapshot?.quiescences == 2)
    }

    /// The continuation of a stream whose consumer side was made and released inside this call.
    private static func continuationOfReleasedStream(
        _ endings: TimeRecorder<[TrackedStreamTermination]>
    ) -> TrackedStream<Int>.Continuation {
        let pair = TrackedStream<Int>.makeStream()
        pair.continuation.onTermination = { ending in endings.update { $0.append(ending) } }
        return pair.continuation
    }
}

/// One buffering policy's expected yields and kept elements for the inputs 1, 2, 3.
struct BufferingCase: Sendable, CustomTestStringConvertible {
    /// The policy.
    let policy: TrackedStreamBuffering
    /// What each `yield` returns.
    let yields: [TrackedStreamYield<Int>]
    /// What the consumer reads after `finish()`.
    let kept: [Int]

    /// The policy, as the test list shows it.
    var testDescription: String {
        "\(policy)"
    }
}

/// The error the group and continuation tests throw.
enum GroupStop: Error, Equatable {
    /// The body asked to stop.
    case requested
}

/// A value tasks of a test record into and the test reads.
final class TimeRecorder<Value: Sendable>: Sendable {
    /// The value.
    private let state: Mutex<Value>

    /// A recorder holding `initial`.
    init(_ initial: Value) {
        state = Mutex(initial)
    }

    /// The value now.
    var value: Value {
        state.withLock { $0 }
    }

    /// Changes the value.
    func update(_ change: (inout Value) -> Void) {
        state.withLock { change(&$0) }
    }
}

/// A raw (untracked) wait a test opens by hand: the task waiting on it stays busy.
private final class RawGate: Sendable {
    /// The waiting continuation, or whether the gate opened first.
    private let state = Mutex(RawGateState.closed)

    /// Waits until `open()`.
    func hold() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let openAlready = state.withLock { state -> Bool in
                guard case .closed = state else {
                    return true
                }
                state = .held(continuation)
                return false
            }
            if openAlready {
                continuation.resume()
            }
        }
    }

    /// Lets the waiter go.
    func open() {
        let held = state.withLock { state -> CheckedContinuation<Void, Never>? in
            defer { state = .open }
            guard case .held(let continuation) = state else {
                return nil
            }
            return continuation
        }
        held?.resume()
    }
}

/// Where a `RawGate` stands.
private enum RawGateState {
    /// Nobody waits and it has not opened.
    case closed
    /// A task waits.
    case held(CheckedContinuation<Void, Never>)
    /// Opened.
    case open
}
