import FabricCore
import Synchronization
import Testing

/// `Activity.reading(_:)` (backbone 3.7; docs/TESTING.md 2 "Processes"): the quiescence count and one condition's state
/// at one moment, without the labels a snapshot lists, for a settle that reads several activities after every wake. It
/// must answer each condition exactly as the waiter for that condition would, and count quiescences as the snapshot
/// does.
struct ActivityReadingTests {
    /// Two tasks parked at external waits, one on the network and one on a local lane: the activity is quiescent but
    /// not idle, settled on both sources but not on the network alone; once both answers came and the tasks ended it is
    /// idle; the count is the snapshot's at both moments.
    @Test func eachConditionReadsAsItsWaiterWouldWithTasksParkedAtExternalWaits() async throws {
        // Arrange
        let activity = Activity.tracked()
        let lanes = Mutex<[TrackedResumer<Void, Never>]>([])
        let roots = ["net.exchange", "keychain.lane"].map { source in
            activity.root(source) {
                await ExternalWait.wait(on: source) { (resumer: TrackedResumer<Void, Never>) in
                    lanes.withLock { $0.append(resumer) }
                }
            }
        }
        await activity.quiescent()
        let parkedCount = try #require(activity.snapshot?.quiescences)

        // Act
        let parked = ReadingsOfEveryCondition(activity)
        lanes.withLock { $0 }.forEach { _ = $0.resume(returning: ()) }
        for root in roots {
            await root.value
        }
        let ended = ReadingsOfEveryCondition(activity)
        let endedCount = try #require(activity.snapshot?.quiescences)

        // Assert
        #expect(parked.quiescent == ActivityReading(quiescences: parkedCount, condition: .holds))
        #expect(parked.idle?.condition == .unmet)
        #expect(parked.networkOnly?.condition == .unmet)
        #expect(parked.bothSources?.condition == .holds)
        #expect(Set([parked.idle, parked.networkOnly, parked.bothSources].map { $0?.quiescences }) == [parkedCount])
        #expect(ended.idle == ActivityReading(quiescences: endedCount, condition: .holds))
        #expect(ended.networkOnly?.condition == .holds)
        #expect(endedCount > parkedCount)
    }

    /// A task holding a raw wait is busy: no condition holds while it is; once it ends every one does and the count has
    /// moved by exactly one. An untracked activity counts nothing and gives no reading.
    @Test func aBusyTaskLeavesEveryConditionUnmetAndItsEndMovesTheCountByOne() async {
        // Arrange
        let activity = Activity.tracked()
        let gate = RawGate()
        let before = activity.reading(.quiescent)
        let root = activity.root("raw") { await gate.hold() }

        // Act
        let busy = ReadingsOfEveryCondition(activity)
        gate.open()
        await root.value
        let ended = ReadingsOfEveryCondition(activity)

        // Assert
        #expect(before == ActivityReading(quiescences: 0, condition: .holds))
        #expect([busy.quiescent, busy.idle, busy.networkOnly, busy.bothSources].map { $0?.condition } == Array(repeating: .unmet, count: 4))
        #expect([ended.quiescent, ended.idle, ended.networkOnly, ended.bothSources] == Array(repeating: ActivityReading(quiescences: 1, condition: .holds), count: 4))
        #expect(Activity.untracked.reading(.idle) == nil)
    }
}

/// One activity read for every condition at one moment.
private struct ReadingsOfEveryCondition {
    /// `.quiescent`.
    let quiescent: ActivityReading?
    /// `.idle`.
    let idle: ActivityReading?
    /// Quiescent waiting only on the network.
    let networkOnly: ActivityReading?
    /// Quiescent waiting only on the network or the local lane.
    let bothSources: ActivityReading?

    /// The readings of `activity` now.
    init(_ activity: Activity) {
        quiescent = activity.reading(.quiescent)
        idle = activity.reading(.idle)
        networkOnly = activity.reading(.quiescentWaitingOnlyOn(["net.exchange"]))
        bothSources = activity.reading(.quiescentWaitingOnlyOn(["net.exchange", "keychain.lane"]))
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
    /// It opened.
    case open
}
