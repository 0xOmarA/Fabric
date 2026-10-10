import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import Foundation

/// Delivery health as PN's scenarios observe it (PN 1.10): the notices in the shared center and each host's `health`
/// events.
extension CenterRecords {
    /// The health notices added so far (identifier prefix `fab1.h.`), with the problem code their tag carries, oldest
    /// first.
    func healthNotices() throws -> [HealthNoticeAdd] {
        try adds().compactMap { add in
            guard case .healthNotice(let tag) = add.request.marker else {
                return nil
            }
            return HealthNoticeAdd(add: add, problem: tag.problem.rawValue)
        }
    }

    /// Waits for a health notice whose problem code starts with `problem`; returns it.
    @discardableResult
    func waitForHealthNotice(_ problem: String, timeout: Duration = .seconds(90)) async throws -> HealthNoticeAdd {
        try await eventuallyFinds("a \(problem) health notice", timeout: timeout, interval: .milliseconds(200)) {
            try healthNotices().first { $0.problem.hasPrefix(problem) }
        }
    }
}

/// One health notice add.
struct HealthNoticeAdd: Sendable {
    /// The add.
    let add: CenterAdd
    /// The problem code of its tag.
    let problem: String
}

extension SystemHost {
    /// The `health` events of `account` so far, as their text.
    func healthStates(of account: AccountKey) -> [String] {
        channel.events(named: "health").compactMap { event in
            guard (try? event.data.decode(String.self, at: "account")) == account.rawValue else {
                return nil
            }
            return try? event.data.decode(String.self, at: "health")
        }
    }

    /// Waits for a `health` event of `account` whose text contains `fragment`.
    func waitForHealth(_ fragment: String, of account: AccountKey, timeout: Duration = .seconds(90)) async throws {
        try await eventually("\(controller.process.name) reports \(fragment)", timeout: timeout, interval: .milliseconds(100)) {
            healthStates(of: account).contains { $0.contains(fragment) }
        }
    }

    /// Jumps the host's awake clock past twice the authorization monitor's reading interval (PN 1.8.1: a read before a
    /// pass's adds is reused for one second of that clock), so after a permission change in the shared center the
    /// host's next pass reads the new permission whatever moment its last pass read the old one; a sleep would only
    /// make that likely.
    func outlastPermissionReading() async throws {
        try await command("advanceClock", ["milliseconds": .number(JSONNumber(HostDurations.milliseconds(AuthorizationMonitor.passReadInterval * 2)))])
    }

    /// How many `activity` events the host reported so far (`HostActivity`): the mark `waitForReconcilerPass(after:)`
    /// looks from.
    func activityMark() -> Int {
        channel.events(named: "activity").count
    }

    /// Waits until a reconciler pass that began after `mark` has ended. Passes never overlap and a pass reads the
    /// store after it began, so every commit and wake signalled before that pass began has been handled by its end;
    /// another pass follows only a later signal.
    func waitForReconcilerPass(after mark: Int, timeout: Duration = .seconds(60)) async throws {
        try await eventually("\(controller.process.name) runs a reconciler pass to its end", timeout: timeout, interval: .milliseconds(20)) {
            let passes = channel.events(named: "activity").dropFirst(mark).filter { (try? $0.data.decode(String.self, at: "work")) == "reconcilerPass" }
            let states = passes.map { (try? $0.data.decode(String.self, at: "state")) ?? "" }
            guard let begun = states.firstIndex(of: "begun") else {
                return false
            }
            return states[begun...].contains("ended")
        }
    }

    /// Jumps the host's clocks forward by `total` of awake time in steps of `step`, so timers due on the way fire in
    /// order (deadlines, the watchdog, the stale-add rule).
    func advanceAwake(by total: Duration, step: Duration = .seconds(30)) async throws {
        var done = Duration.zero
        while done < total {
            let jump = min(step, total - done)
            try await command("advanceClock", ["milliseconds": .number(JSONNumber(HostDurations.milliseconds(jump)))])
            done += jump
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}

extension SystemHost {
    /// Delivers the response `action` (with `text` for a reply) to the notification of `add`, as the platform hands it
    /// to this host's delegate: the identifier, the category and the activation URL from the notification's `userInfo`.
    @discardableResult
    func respond(to add: CenterAdd, action: String, text: String? = nil) async throws -> String {
        var arguments: [JSONObject.Member] = [
            JSONObject.Member(key: "identifier", value: .string(add.request.identifier.rawValue)),
            JSONObject.Member(key: "category", value: .string(add.request.category.rawValue)), JSONObject.Member(key: "action", value: .string(action)),
            JSONObject.Member(key: "activation", value: .string(add.request.activation.text)),
        ]
        if let text {
            arguments.append(JSONObject.Member(key: "text", value: .string(text)))
        }
        return try await command("respond", .object(JSONObject(members: arguments))).decode(String.self, at: "outcome")
    }
}

/// A fault rule on `/sync` continuations and the proxy log position from which its applications are counted.
struct SyncFault: Sendable {
    /// The rule.
    let rule: ProxyRuleID
    /// The proxy log's length when the rule was added.
    let mark: Int
}

extension SystemScenario {
    /// Adds `fault` for the next `times` `/sync` continuations. The proxy applies every matching rule to a request at
    /// once, so a scenario that needs faults one after another adds the next only after `waitForSyncFault` saw this one
    /// applied.
    func addSyncFault(_ fault: ProxyFault, times: Int) async throws -> SyncFault {
        let mark = try await logMark()
        let rule = try await proxy.addRule(SystemSync.continuation, fault, times: times)
        return SyncFault(rule: rule, mark: mark)
    }

    /// Waits until the proxy finished `times` `/sync` requests since `fault` was added whose log entry `applied` matches.
    func waitForSyncFault(_ fault: SyncFault, times: Int, where applied: (ProxyLogEntry) -> Bool) async throws {
        try await eventually("the proxy applied a /sync fault \(times) times", timeout: .seconds(90), interval: .milliseconds(100)) {
            try await syncLog(since: fault.mark).filter { $0.progress == .finished && applied($0) }.count >= times
        }
    }
}
