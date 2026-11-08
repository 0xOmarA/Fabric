internal import FabricAccount
internal import FabricCore
internal import FabricRuntime
internal import FabricSync
internal import FabricTestTime

/// The host's clocks (backbone 3.7; docs/TESTING.md 2), chosen by `--clock`: every component of the host takes its time
/// from `source`, so the coordinator's deadlines, the custodian, the receipt gate, the reconciler, the stop bound and the
/// receipts' stamps all move together.
///
/// Under `manual` they are one `ManualTimeSource`, which moves only when a control line advances it: `advanceClock`
/// wakes the due sleepers one at a time in deadline order and answers once every tracked task of the host has reached
/// its next wait, so a test steps the host's timers exactly and never waits on real time. Its receipts are stamped
/// with `MachineClock.manual` from the shared epoch, so the hosts of one test compare receipts as processes of one
/// machine do. Under `system` they are the system clocks, which nothing moves; that mode exists for the one real-time
/// smoke test per role.
///
/// ```swift
/// let time = await HostTime.start(options.clock)
/// let coordinator = RequestCoordinator(configuration: CoordinatorConfiguration(..., time: time.source, ...))
/// ```
enum HostTime: Sendable {
    /// One manual source, and the epoch its receipts are stamped from: the machine clock's reading at the source's start,
    /// before the machine sleep before launch moved it.
    case manual(ManualTimeSource, MachineEpoch)
    /// The system clocks.
    case system

    /// The clocks of `choice`: a manual source moved by the machine sleep before launch, or the system clocks.
    static func start(_ choice: HostClockChoice) async -> HostTime {
        switch choice {
        case .manual(let start):
            let manual = ManualTimeSource()
            let epoch = MachineEpoch(nanosecondsSinceBoot: start.epochNanoseconds, origin: manual.timeSource.continuousNow)
            await manual.sleepMachine(for: start.slept)
            return .manual(manual, epoch)
        case .system:
            return .system
        }
    }

    /// The clocks in the shape components take them.
    var source: TimeSource {
        switch self {
        case .manual(let manual, _): manual.timeSource
        case .system: TimeSource.system
        }
    }

    /// How long an app host retries `app.lock` while another instance holds it. On the system clocks 5 s, so a second
    /// copy whose first quits within that window still starts and one beside a running copy is refused after it
    /// (PN-S33). On a manual clock none: the lock is taken before the control reader starts, so no line could advance a
    /// retry's sleep and the host would wait forever, writing neither `ready` nor `failed`; a held lock is refused at
    /// the first attempt instead, and a test that wants the second copy to wait launches it after the first quit.
    var appLockRetry: Duration {
        switch self {
        case .manual: .zero
        case .system: .seconds(5)
        }
    }

    /// The backoff jitter of the owners' sync engines, intent engines and loop supervisors (backbone 4.6, 6.4;
    /// `RuntimeEnvironment.syncJitter`). On a manual clock a factor of 1, the policy's full delay, so a test that advances
    /// past a failure knows whether the retry went out: with a random factor a halted catch-up's first retry (2 s × a
    /// factor in (0, 1]) falls inside a 50 ms step one time in forty and applies the response a second time
    /// (CR-W13-144). On the system clocks random, as every role composes it.
    var syncJitter: SyncJitter {
        switch self {
        case .manual: .none
        case .system: .random
        }
    }

    /// How the runtime stamps its receipts: from the epoch on a manual clock (in the boot session `host` reports, none
    /// when it cannot be read), from the machine's clock otherwise.
    func stamping(host: any HostIdentitySource) -> MachineStamping {
        switch self {
        case .manual(_, let epoch):
            guard let boot = try? host.bootSession() else {
                return .clock(.unavailable)
            }
            return .clock(.manual(epoch: epoch, bootSession: boot.bytes))
        case .system:
            return .hostBootSession
        }
    }
}
