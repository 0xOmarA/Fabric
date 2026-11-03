import FabricCore
import Synchronization
import Testing

/// `Activity.idle()` (backbone 3.7, CR-W13-28): idle is quiescence with no task parked at an external wait, the state in
/// which nothing more happens without a new stimulus. Absence is proven by cancelling a waiter while the state cannot
/// hold: its answer says whether it returned because the state held or because it was cancelled.
struct ActivityIdleTests {
    /// A task parked at an external wait leaves the activity quiescent but not idle: a waiter cancelled meanwhile
    /// answers `cancelled`, and once the answer was handled and the task parked at a tracked wait, idle is reached.
    @Test func pendingExternalWaitKeepsTheActivityFromBeingIdle() async {
        // Arrange
        let activity = Activity.tracked()
        let signal = WakeSignal()
        let pending = TimeRecorder<TrackedResumer<Void, Never>?>(nil)
        let root = activity.root("exchange") {
            await ExternalWait.wait(on: "net.exchange") { (resumer: TrackedResumer<Void, Never>) in
                pending.update { $0 = resumer }
            }
            await signal.wait(since: 0)
        }
        await activity.quiescent()

        // Act
        let waiter = Task { await activity.idle() }
        waiter.cancel()
        let whilePending = await waiter.value
        _ = pending.value?.resume(returning: ())
        let afterAnswer = await activity.idle()

        // Assert
        #expect(whilePending == .cancelled)
        #expect(afterAnswer == .reached)
        let idle = activity.snapshot
        #expect(idle?.external == [])
        #expect(idle?.parked == ["exchange"])
        #expect(idle?.busy == 0)
        signal.notify()
        await root.value
    }

    /// A busy task keeps the activity from being idle even with no external wait pending: a waiter cancelled while the
    /// task holds a raw wait answers `cancelled`, and idle is reached once the task ends.
    @Test func busyTaskKeepsTheActivityFromBeingIdle() async {
        // Arrange
        let activity = Activity.tracked()
        let gate = HeldGate()
        let root = activity.root("raw") { await gate.hold() }

        // Act
        let waiter = Task { await activity.idle() }
        waiter.cancel()
        let whileBusy = await waiter.value
        gate.open()
        await root.value
        let afterEnd = await activity.idle()

        // Assert
        #expect(whileBusy == .cancelled)
        #expect(afterEnd == .reached)
        #expect(activity.snapshot?.live == 0)
    }

    /// A task parked at an external wait on a source the caller names leaves the activity idle except for that source:
    /// the named wait is reached at once while plain `idle()` and a wait naming another source are not, and those are
    /// reached once the external answer came and the task parked at a tracked wait.
    @Test func externalWaitOnANamedSourceIsIdleOnlyForTheCallerThatNamesIt() async {
        // Arrange
        let activity = Activity.tracked()
        let signal = WakeSignal()
        let pending = TimeRecorder<TrackedResumer<Void, Never>?>(nil)
        let root = activity.root("exchange") {
            await ExternalWait.wait(on: "net.exchange") { (resumer: TrackedResumer<Void, Never>) in
                pending.update { $0 = resumer }
            }
            await signal.wait(since: 0)
        }
        await activity.quiescent()

        // Act
        let named = await activity.idle(exceptWaitsOn: ["net.exchange"])
        let other = Task { await activity.idle(exceptWaitsOn: ["keychain.lane"]) }
        other.cancel()
        let otherWhilePending = await other.value
        let plain = Task { await activity.idle() }
        plain.cancel()
        let plainWhilePending = await plain.value
        _ = pending.value?.resume(returning: ())
        let otherAfterAnswer = await activity.idle(exceptWaitsOn: ["keychain.lane"])

        // Assert
        #expect(named == .reached)
        #expect(otherWhilePending == .cancelled)
        #expect(plainWhilePending == .cancelled)
        #expect(otherAfterAnswer == .reached)
        #expect(activity.snapshot?.external == [])
        signal.notify()
        await root.value
    }

    /// A waiter naming one source, parked while a task waits externally on another source, is resumed by the
    /// quiescence that follows that wait's answer: it waited for the answer rather than returning with it pending.
    @Test func waiterNamingOneSourceIsResumedOnlyAfterAnotherSourcesAnswer() async {
        // Arrange
        let activity = Activity.tracked()
        let signal = WakeSignal()
        let pending = TimeRecorder<TrackedResumer<Void, Never>?>(nil)
        let root = activity.root("keychain") {
            await ExternalWait.wait(on: "keychain.lane") { (resumer: TrackedResumer<Void, Never>) in
                pending.update { $0 = resumer }
            }
            await signal.wait(since: 0)
        }
        await activity.quiescent()
        let waiter = Task { await activity.idle(exceptWaitsOn: ["net.exchange"]) }

        // Act
        _ = pending.value?.resume(returning: ())
        let end = await waiter.value

        // Assert
        #expect(end == .reached)
        #expect(activity.snapshot?.external == [])
        #expect(activity.snapshot?.parked == ["keychain"])
        signal.notify()
        await root.value
    }

    /// An untracked activity counts nothing, so idle is reached at once.
    @Test func untrackedActivityIsIdleAtOnce() async {
        // Arrange
        let activity = Activity.untracked

        // Act
        let end = await activity.idle()

        // Assert
        #expect(end == .reached)
    }
}

/// A raw (untracked) wait a test opens by hand: the task waiting on it stays busy.
private final class HeldGate: Sendable {
    /// The waiting continuation, or whether the gate opened first.
    private let state = Mutex(HeldGateState.closed)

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

/// Where a `HeldGate` stands.
private enum HeldGateState {
    /// Nobody waits and it has not opened.
    case closed
    /// A task waits.
    case held(CheckedContinuation<Void, Never>)
    /// It opened.
    case open
}
