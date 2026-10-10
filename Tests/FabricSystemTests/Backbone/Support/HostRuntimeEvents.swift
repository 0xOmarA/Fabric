import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// The events a host writes for what its runtime did, beyond ownership (PN 4.4): each reconciler pass that ended
/// (`reconcilerPass`) and each answer of the app host's holder probe (`holderProbe`). They are the sync points of tests
/// that must show a state in which nothing may happen: the test waits for the pass, or the escalation's probe, that
/// would have acted, instead of a fixed time.
extension SystemHost {
    /// Every `reconcilerPass` event of `account` so far, oldest first.
    func reconcilerPasses(of account: AccountKey) -> [ReconcilerPassEvent] {
        channel.events(named: "reconcilerPass").compactMap { ReconcilerPassEvent($0) }.filter { $0.account == account }
    }

    /// Waits for a regular pass of `account` that completed (it removed, added and recorded what its plan asked for)
    /// after the first `skipping` passes; returns it.
    @discardableResult
    func waitForCompletedPass(of account: AccountKey, skipping: Int = 0, timeout: Duration = .seconds(60)) async throws -> ReconcilerPassEvent {
        try await eventuallyFinds("\(controller.process.name) completes a reconciler pass", timeout: timeout, interval: .milliseconds(20)) {
            if let exit = controller.process.exit {
                throw HarnessFailure.processExited(name: controller.process.name, exit: exit, logTail: controller.process.logTail(lines: 80))
            }
            return reconcilerPasses(of: account).dropFirst(skipping).first { $0.kind == "regular" && $0.ending == "completed" }
        }
    }

    /// Every `holderProbe` event so far, oldest first.
    func holderProbes() -> [HolderProbeEvent] {
        channel.events(named: "holderProbe").compactMap { HolderProbeEvent($0) }
    }

    /// The reason of `account`'s `yielding` state after its last `owning` one, `nil` while the host has not yielded
    /// since.
    func yieldReason(of account: AccountKey) -> String? {
        let events = ownership(of: account)
        guard let lastOwning = events.lastIndex(where: { $0.state == "owning" }) else {
            return nil
        }
        return events[lastOwning...].last { $0.state == "yielding" }?.reason
    }

    /// Waits until the host's lease of `account` ended: it yielded and moved on to `observing`, or the process
    /// exited; returns how.
    func waitForLeaseEnding(of account: AccountKey, timeout: Duration = .seconds(60)) async throws -> LeaseEnding {
        try await eventuallyFinds("\(controller.process.name) ends its lease", timeout: timeout, interval: .milliseconds(20)) {
            if hasExited {
                return LeaseEnding.exited
            }
            let afterOwning = ownership(of: account).drop { $0.state != "owning" }
            guard afterOwning.contains(where: { $0.state == "observing" }), let reason = yieldReason(of: account) else {
                return nil
            }
            return LeaseEnding.yielded(reason: reason)
        }
    }
}

/// How a host's lease ended.
enum LeaseEnding: Sendable, Equatable {
    /// It yielded for this `YieldReason` (`requested`, `terminating`, `loggingOut`, `fenced`) and kept running.
    case yielded(reason: String)
    /// The process exited.
    case exited
}

/// One `reconcilerPass` event of a host.
struct ReconcilerPassEvent: Sendable, Equatable {
    /// The account.
    let account: AccountKey
    /// `regular` or `last`.
    let kind: String
    /// `completed`, `stopped` or `presenterFailed`.
    let ending: String
    /// The requests the presenter accepted.
    let adds: Int
    /// The adds the pass recorded.
    let recorded: Int

    /// The event of a peer event, `nil` when it is not one.
    init?(_ event: PeerEvent) {
        guard let account = try? event.data.decode(AccountKey.self, at: "account"), let kind = try? event.data.decode(String.self, at: "kind"),
            let ending = try? event.data.decode(String.self, at: "ending"), let adds = try? event.data.decode(Int.self, at: "adds"),
            let recorded = try? event.data.decode(Int.self, at: "recorded")
        else {
            return nil
        }
        self.account = account
        self.kind = kind
        self.ending = ending
        self.adds = adds
        self.recorded = recorded
    }
}

/// One `holderProbe` event of an app host: what its escalation asked about a lock holder and what the process table
/// answered.
struct HolderProbeEvent: Sendable, Equatable {
    /// The holder's pid.
    let pid: Int32
    /// `headlessRole`, `uiRole`, `unconfirmed` or `notRunning`.
    let answer: String

    /// The event of a peer event, `nil` when it is not one.
    init?(_ event: PeerEvent) {
        guard let wide = try? event.data.decode(Int64.self, at: "pid"), let pid = Int32(exactly: wide), let answer = try? event.data.decode(String.self, at: "answer") else {
            return nil
        }
        self.pid = pid
        self.answer = answer
    }
}
