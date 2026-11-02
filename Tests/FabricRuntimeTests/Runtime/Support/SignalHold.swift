import FabricCore
import FabricStore
import Synchronization

/// A test's hold on the signals another process of a unit posts (`UnitSignalLink.held`): until `release()` every post
/// waits here, as a notification the center has not delivered yet; `release()` delivers the held posts in the order they
/// were made, and every later post goes through at once. So a test chooses the moment the unit's process hears the
/// other's `yieldRequested`, and reads what the other process did before it was heard.
///
/// ```swift
/// let hold = SignalHold()
/// let app = try ProcessRuntime(environment: unit.otherProcess(role: .app, signals: .held(hold)), ...)
/// await appStates.waitFor { $0 == .observing(.waitingForYield) }   // the agent has heard nothing yet
/// hold.release()                                                    // now it hears the yield request
/// ```
final class SignalHold: Sendable {
    /// The posts held so far, or that the hold was released.
    private let state = Mutex(SignalHoldState.holding([]))

    /// A hold that keeps every post until released.
    init() {}

    /// Posts `signal` through `target` at once once the hold was released, otherwise keeps it for `release()`.
    func post(_ signal: ProcessSignal, through target: any ProcessSignals) {
        state.withLock { state in
            switch state {
            case .holding(let held):
                state = .holding(held + [HeldPost(signal: signal, target: target)])
            case .released:
                target.post(signal)
            }
        }
    }

    /// Delivers every held post in the order it was made and lets every later post through at once. The delivery runs
    /// inside the hold's lock, so no later post can overtake a held one.
    func release() {
        state.withLock { state in
            if case .holding(let held) = state {
                for post in held {
                    post.target.post(post.signal)
                }
            }
            state = .released
        }
    }
}

/// Whether a `SignalHold` still keeps posts back.
private enum SignalHoldState: Sendable {
    /// These posts wait, oldest first.
    case holding([HeldPost])
    /// Every post goes through at once.
    case released
}

/// One post a `SignalHold` keeps back: the signal and the signals it was posted through.
private struct HeldPost: Sendable {
    /// The posted signal.
    let signal: ProcessSignal
    /// Where the post goes once the hold is released.
    let target: any ProcessSignals
}

/// The signals of another process of a unit whose posts go through a `SignalHold`: it hears the unit's signals at once
/// (`incoming()` is the unit's), and its own posts reach both processes once the hold lets them through.
struct HeldSignals: ProcessSignals {
    /// The unit's signals, which both processes hear.
    let base: any ProcessSignals
    /// The hold the posts go through.
    let hold: SignalHold

    /// Posts `signal` through the hold.
    func post(_ signal: ProcessSignal) {
        hold.post(signal, through: base)
    }

    /// The unit's signals: the unit's posts at once, this process's own once the hold released them.
    func incoming() -> TrackedStream<ProcessSignal> {
        base.incoming()
    }
}
