import FabricCore
@testable import FabricHostKit
import FabricStore
import Synchronization

/// The process signals between the members of one `HostRig` (backbone 2.5, F13), standing in for
/// `DistributedNotificationCenter` between the hosts of a root.
///
/// A member posts through its own port (`RigSignalPort`); the post reaches every other member's subscribers before
/// `post` returns, in post order, so a signal is never in transit when the rig settles. A member never receives its
/// own posts (its `LoopbackSignals` delivers those locally), a member that ignores yield requests drops them as a
/// `FabricHost` started with `--ignore-yields true` does, a paused member's signals are held until it resumes (a stopped
/// process reads its notifications once continued), and a member that ended or was abandoned neither posts nor
/// receives any more. Every post, delivery, hold and drop is counted.
///
/// ```swift
/// let bus = RigSignalBus(timeline: rig.time)
/// let port = bus.port(for: 900_001, yieldRequests: .handled)
/// port.post(.yieldRequested(account))   // reaches every other member's `incoming()` now
/// #expect(bus.counts.delivered == 1)
/// ```
final class RigSignalBus: Sendable {
    /// The members' subscribers, held signals and the counts.
    private let state = Mutex(BusState())
    /// The rig's time, told of every signal a test injects.
    private let timeline: RigTime

    /// A bus with no member, whose injected signals are stimuli of `timeline`.
    init(timeline: RigTime) {
        self.timeline = timeline
    }

    /// The port of the member with pid `member`, which handles yield requests as `yieldRequests` says; the member
    /// takes part from now on.
    func port(for member: Int32, yieldRequests: YieldRequestHandling) -> RigSignalPort {
        let received = TrackedFanOut<ProcessSignal>(buffering: .bufferingNewest(256))
        state.withLock { $0.members[member] = BusMember(received: received, yieldRequests: yieldRequests) }
        return RigSignalPort(bus: self, member: member, received: received)
    }

    /// Delivers `signal`, posted by `member`, to every other member now: published to a running member, held for a
    /// paused one, dropped for a member that ignores yield requests. A post from a member that left is dropped.
    func post(_ signal: ProcessSignal, from member: Int32) {
        state.withLock { state in
            guard state.members[member] != nil else {
                state.counts.droppedFromGone += 1
                return
            }
            state.counts.posted += 1
            for pid in state.members.keys.sorted() where pid != member {
                state.deliver(signal, to: pid)
            }
        }
    }

    /// Delivers `signal` to `member` alone, as if a process outside the rig had posted it (a test's stimulus).
    func inject(_ signal: ProcessSignal, to member: Int32) {
        timeline.stimulus()
        state.withLock { state in
            state.counts.posted += 1
            state.deliver(signal, to: member)
        }
    }

    /// Holds every signal for `member` from now until `resume(_:)`.
    func pause(_ member: Int32) {
        state.withLock { $0.members[member]?.paused = true }
    }

    /// Delivers the signals held for `member`, in post order, and delivers the later ones as they come.
    func resume(_ member: Int32) {
        state.withLock { state in
            guard var entry = state.members[member] else {
                return
            }
            let held = entry.held
            entry.held = []
            entry.paused = false
            state.members[member] = entry
            for signal in held {
                state.counts.held -= 1
                state.deliver(signal, to: member)
            }
        }
    }

    /// Takes `member` off the bus: it ended or was abandoned, so it posts and receives nothing more; signals held for
    /// it are dropped.
    func remove(_ member: Int32) {
        state.withLock { state in
            guard let entry = state.members.removeValue(forKey: member) else {
                return
            }
            state.counts.held -= entry.held.count
            state.counts.droppedForGone += entry.held.count
        }
    }

    /// The counts so far.
    var counts: RigSignalCounts {
        state.withLock { $0.counts }
    }
}

/// One member's signals as its platform carries them (`HostPlatform.signals`): its posts go to the rig's bus, the
/// other members' arrive in its subscribers.
final class RigSignalPort: HostSignalPort {
    /// The bus.
    private let bus: RigSignalBus
    /// The member's pid.
    private let member: Int32
    /// What reaches the member's subscribers.
    private let received: TrackedFanOut<ProcessSignal>

    /// The port of `member` on `bus`, publishing into `received`.
    fileprivate init(bus: RigSignalBus, member: Int32, received: TrackedFanOut<ProcessSignal>) {
        self.bus = bus
        self.member = member
        self.received = received
    }

    /// Posts `signal` to every other member of the rig.
    func post(_ signal: ProcessSignal) {
        bus.post(signal, from: member)
    }

    /// Signals the other members posted after this call.
    func incoming() -> TrackedStream<ProcessSignal> {
        received.subscribe()
    }

    /// Refused: a rig member's signals come from the bus, never from `signal` lines (a test injects one with
    /// `RigSignalBus.inject(_:to:)`).
    func relayed(_ signal: ProcessSignal) -> RelayedSignal {
        .refused
    }
}

/// What a rig's bus carried.
struct RigSignalCounts: Sendable, Equatable {
    /// Signals posted by members (and injected by the test).
    var posted = 0
    /// Signals that reached a member's subscribers.
    var delivered = 0
    /// Signals held for a paused member now.
    var held = 0
    /// Yield requests a member that ignores them dropped.
    var droppedYieldRequests = 0
    /// Posts from a member that had left the bus.
    var droppedFromGone = 0
    /// Held signals dropped because their member left.
    var droppedForGone = 0
}

/// One member on the bus.
private struct BusMember {
    /// Its subscribers.
    let received: TrackedFanOut<ProcessSignal>
    /// What it does with yield requests.
    let yieldRequests: YieldRequestHandling
    /// Whether the member is paused.
    var paused = false
    /// Signals held while it is paused, in post order.
    var held: [ProcessSignal] = []
}

/// What the bus holds.
private struct BusState {
    /// The members, by pid.
    var members: [Int32: BusMember] = [:]
    /// The counts.
    var counts = RigSignalCounts()

    /// Delivers `signal` to `member`: dropped for a member that ignores yield requests (or that is gone), held for a
    /// paused one, published to the others.
    mutating func deliver(_ signal: ProcessSignal, to member: Int32) {
        guard var entry = members[member] else {
            counts.droppedForGone += 1
            return
        }
        if case .yieldRequested = signal, case .ignored = entry.yieldRequests {
            counts.droppedYieldRequests += 1
            return
        }
        if entry.paused {
            entry.held.append(signal)
            members[member] = entry
            counts.held += 1
            return
        }
        entry.received.publish(signal)
        counts.delivered += 1
    }
}
