internal import FabricCore
internal import Synchronization

/// One job on an item's `KeychainItemLane` whose submitter can later make sure it no longer touches the item:
/// a job that has not started is withdrawn and never runs, and one that is running is awaited until it ends.
///
/// The watermark mirror needs this because a Keychain call is never cancelled (EI 1.6, K2): when the mirror's
/// deadline passes, its read-compare-update keeps running, or still waits behind an earlier call on the lane.
/// The yielding owner's `CustodyMirror.finish()` settles every such job before the writer closes, so the next
/// owner's mirror never writes the item while this process's write can still land (EI 1.7, backbone 3.3).
///
/// ```swift
/// let job = WithdrawableJob()
/// lane.enqueue { job.run { call.answer(body(backend)) } }
/// // later, before the lease ends:
/// await job.settle()
/// ```
final class WithdrawableJob: Sendable {
    /// Where the job is, and who waits for it to end.
    private let state = Mutex(JobPhase.queued)

    /// A job that has not started.
    init() {}

    /// Whether the job may still touch the item: it is queued or running.
    var isOutstanding: Bool {
        state.withLock { phase in
            switch phase {
            case .queued, .running: true
            case .ended, .withdrawn: false
            }
        }
    }

    /// Runs `body` on the lane thread unless the job was withdrawn first, then resumes everyone settling it.
    func run(_ body: () -> Void) {
        let admitted = state.withLock { phase -> Bool in
            switch phase {
            case .queued:
                phase = .running(settlers: [])
                return true
            case .running, .ended, .withdrawn:
                return false
            }
        }
        guard admitted else {
            return
        }
        body()
        let settlers = state.withLock { phase -> [TrackedResumer<Void, Never>] in
            switch phase {
            case .running(let settlers):
                phase = .ended
                return settlers
            case .queued, .ended, .withdrawn:
                return []
            }
        }
        settlers.forEach { $0.resume(returning: ()) }
    }

    /// Returns once the job can no longer touch the item: at once when it had not started (it is withdrawn
    /// and never runs) or already ended, otherwise when its running body ends.
    ///
    /// The wait ignores the settling task's cancellation on purpose: returning early would let the caller
    /// close its writer while the Keychain write can still land, which is exactly what settling prevents. It is an
    /// `ExternalWait` (backbone 3.7): the lane's thread ends it.
    func settle() async {
        await ExternalWait.wait(on: "keychain.lane") { (resumer: TrackedResumer<Void, Never>) in
            let settled = state.withLock { phase -> Bool in
                switch phase {
                case .queued:
                    phase = .withdrawn
                    return true
                case .running(let settlers):
                    phase = .running(settlers: settlers + [resumer])
                    return false
                case .ended, .withdrawn:
                    return true
                }
            }
            if settled {
                resumer.resume(returning: ())
            }
        }
    }
}

/// Where a `WithdrawableJob` is.
private enum JobPhase {
    /// Waiting on the lane behind earlier calls.
    case queued
    /// Running on the lane thread; the settlers resume when it ends.
    case running(settlers: [TrackedResumer<Void, Never>])
    /// Ran to its end.
    case ended
    /// Withdrawn before it started; it never runs.
    case withdrawn
}
