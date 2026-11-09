import FabricCore
import Synchronization

/// A step a test holds, as a slow store or server would: each `pass()` parks until `release()`, as an external wait
/// (`test.heldGate`), which the test counts as one only it ends (`AppScene.waitEndedOnlyByTheTest(HeldGate.wait)`), so
/// the scene rests while the step waits and the test acts in between; once released, every waiting and later pass goes
/// through at once.
final class HeldGate: Sendable {
    /// The wait a held pass parks at.
    static let wait = "test.heldGate"

    /// Where the gate stands.
    private let state = Mutex(GateState.closed([]))

    /// A closed gate.
    init() {}

    /// How many passes wait at the gate now, read without awaiting, so a scene's wait reads it at rest.
    var waiting: Int {
        state.withLock { state in
            if case .closed(let resumers) = state {
                return resumers.count
            }
            return 0
        }
    }

    /// Waits until the gate is released (at once once it was).
    func pass() async {
        await ExternalWait.wait(on: Self.wait) { (resumer: TrackedResumer<Void, Never>) in
            let open = state.withLock { state -> Bool in
                switch state {
                case .closed(let resumers):
                    state = .closed(resumers + [resumer])
                    return false
                case .open:
                    return true
                }
            }
            if open {
                _ = resumer.resume(returning: ())
            }
        }
    }

    /// Lets every waiting and later pass through.
    func release() {
        let waiting = state.withLock { state -> [TrackedResumer<Void, Never>] in
            defer { state = .open }
            if case .closed(let resumers) = state {
                return resumers
            }
            return []
        }
        for resumer in waiting {
            _ = resumer.resume(returning: ())
        }
    }
}

/// Where a `HeldGate` stands.
private enum GateState {
    /// Closed, with the passes waiting at it.
    case closed([TrackedResumer<Void, Never>])
    /// Released: every pass goes through.
    case open
}
