import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import Synchronization

/// Process signals whose new subscriptions a test can hold back (BB 2.5): a subscriber whose task the scheduler runs
/// late. From `holdNewSubscriptions()` until `admitHeldSubscriptions()`, a stream `incoming()` hands out receives only
/// the signals delivered after the admission, as if its `incoming()` had been called then; a subscription made before
/// the hold receives every later signal, as `LoopbackSignals` and `DistributedProcessSignals` deliver them.
///
/// It stands for one process's own signals (`ownPosts: .delivered`: a post reaches this process's subscriptions, as a
/// loopback delivers it) or for the platform under a `LoopbackSignals` (`ownPosts: .dropped`: a post goes to the other
/// processes, which the test does not model, and `deliver(_:)` is another process's post).
///
/// ```swift
/// let signals = HeldSubscriptionSignals(ownPosts: .delivered)
/// signals.holdNewSubscriptions()
/// let late = signals.incoming()           // held
/// signals.post(.accountsChanged)          // not delivered to `late`
/// signals.admitHeldSubscriptions()        // `late` receives what is posted from now on
/// ```
final class HeldSubscriptionSignals: ProcessSignals {
    /// What becomes of this process's own posts.
    enum OwnPosts: Sendable {
        /// They reach this process's subscriptions.
        case delivered
        /// They go to other processes only, which nobody models here.
        case dropped
    }

    /// The subscriptions and whether new ones are held.
    private let state = Mutex(HeldSubscriptionState())
    /// What becomes of this process's own posts.
    private let ownPosts: OwnPosts

    /// Signals whose own posts go as `ownPosts` says, holding nothing back yet.
    init(ownPosts: OwnPosts) {
        self.ownPosts = ownPosts
    }

    /// This process's post.
    func post(_ signal: ProcessSignal) {
        switch ownPosts {
        case .delivered: deliver(signal)
        case .dropped: break
        }
    }

    /// Delivers `signal` to every admitted subscription now (another process's post when these are a platform).
    func deliver(_ signal: ProcessSignal) {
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

    /// Admits every held subscription, which receives what is delivered from now on, and holds no new one.
    func admitHeldSubscriptions() {
        state.withLock { state in
            state.admitted += state.held
            state.held = []
            state.holding = false
        }
    }
}

/// The subscriptions of a `HeldSubscriptionSignals`.
private struct HeldSubscriptionState: Sendable {
    /// Whether new subscriptions are held.
    var holding = false
    /// The subscriptions that receive what is delivered.
    var admitted: [TrackedStream<ProcessSignal>.Continuation] = []
    /// The subscriptions held back.
    var held: [TrackedStream<ProcessSignal>.Continuation] = []
}

/// The creation-recovery observer of an app runtime that holds back `signals`' new subscriptions once its creation
/// recovery ran (EI 1.9): the first step of `ProcessRuntime.run()` after its signal subscriptions, and before it adds
/// the helpers whose tasks would otherwise subscribe on their own. A test then sees what a subscription made in a
/// helper's own task, after the account set was first read, would have missed.
struct HoldingSubscriptionsAtRecovery: CreationRecoveryObserver {
    /// The signals whose new subscriptions are held.
    let signals: HeldSubscriptionSignals

    /// Holds `signals`' new subscriptions.
    func recovered(_ resolutions: [CreationResolution]) async {
        signals.holdNewSubscriptions()
    }
}

/// Another process's side of the signals of a unit whose process's platform is `platform`: its posts reach the unit's
/// process through the platform (`HeldSubscriptionSignals.deliver(_:)`), and it hears nothing.
struct AnotherProcessSignals: ProcessSignals {
    /// The unit's process's platform.
    let platform: HeldSubscriptionSignals

    /// Delivers `signal` to the unit's process through its platform.
    func post(_ signal: ProcessSignal) {
        platform.deliver(signal)
    }

    /// Nothing.
    func incoming() -> TrackedStream<ProcessSignal> {
        .ended()
    }
}
