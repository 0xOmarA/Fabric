import FabricAgentRole
import FabricCore
import FabricRuntime
import FabricStore
import Synchronization

/// Process signals whose new subscriptions a test can hold back (BB 2.5): a subscriber whose task the scheduler runs
/// late. From `holdNewSubscriptions()` until `admitHeldSubscriptions()`, a stream `incoming()` hands out receives only
/// the signals posted after the admission, as if its `incoming()` had been called then; a subscription made before the
/// hold receives every later post. A post reaches every admitted subscription, as `LoopbackSignals` delivers this
/// process's own posts and `DistributedProcessSignals` the other processes'.
///
/// ```swift
/// let signals = HoldingSignals()
/// signals.holdNewSubscriptions()
/// let late = signals.incoming()           // held
/// signals.post(.accountsChanged)          // not delivered to `late`
/// signals.admitHeldSubscriptions()        // `late` receives what is posted from now on
/// ```
final class HoldingSignals: ProcessSignals {
    /// The subscriptions and whether new ones are held.
    private let state = Mutex(HoldingState())

    /// Signals that hold nothing back yet.
    init() {}

    /// Delivers `signal` to every admitted subscription now.
    func post(_ signal: ProcessSignal) {
        let admitted = state.withLock { $0.admitted }
        for continuation in admitted {
            continuation.yield(signal)
        }
    }

    /// A subscription: admitted now, or held until `admitHeldSubscriptions()` while new ones are held.
    func incoming() -> TrackedStream<ProcessSignal> {
        let pair = TrackedStream<ProcessSignal>.makeStream(bufferingPolicy: .unbounded)
        state.withLock { state in
            if state.holding {
                state.held.append(pair.continuation)
            } else {
                state.admitted.append(pair.continuation)
            }
        }
        return pair.stream
    }

    /// Holds every subscription made from now on.
    func holdNewSubscriptions() {
        state.withLock { $0.holding = true }
    }

    /// Admits every held subscription, which receives what is posted from now on, and holds no new one.
    func admitHeldSubscriptions() {
        state.withLock { state in
            state.admitted += state.held
            state.held = []
            state.holding = false
        }
    }
}

/// The subscriptions of a `HoldingSignals`.
private struct HoldingState: Sendable {
    /// Whether new subscriptions are held.
    var holding = false
    /// The subscriptions that receive what is posted.
    var admitted: [TrackedStream<ProcessSignal>.Continuation] = []
    /// The subscriptions held back.
    var held: [TrackedStream<ProcessSignal>.Continuation] = []
}

/// The agent's standing as an account is signed in while the lifecycle first reads it (agent access 2.3): agent access
/// on and no account (`serving(.noAccounts)`) at the startup's read and the lifecycle's first read, which runs
/// `signIn` once its answer is taken, so it answers the standing from before the sign-in, as a read whose snapshot
/// predates the commit does; every later read finds the account (`wanted`).
actor SignInDuringFirstRead: AgentStandingSource {
    /// Signs the account in: posts its `accountsChanged`.
    private let signIn: @Sendable () -> Void
    /// The reads so far.
    private(set) var reads = 0

    /// A standing whose lifecycle's first read runs `signIn`.
    init(signIn: @escaping @Sendable () -> Void) {
        self.signIn = signIn
    }

    /// The standing before the sign-in, then after it.
    func read() async -> StandingRead {
        reads += 1
        switch reads {
        case 1:
            return .read(.serving(.noAccounts))
        case 2:
            signIn()
            return .read(.serving(.noAccounts))
        default:
            return .read(.wanted)
        }
    }
}

/// The exits a role's task group reported, in order.
final class ExitLog: Sendable {
    /// The exits.
    private let state = Mutex<[AgentExit]>([])

    /// Records `exit`.
    func append(_ exit: AgentExit) {
        state.withLock { $0.append(exit) }
    }

    /// The exits so far.
    var entries: [AgentExit] {
        state.withLock { $0 }
    }
}
