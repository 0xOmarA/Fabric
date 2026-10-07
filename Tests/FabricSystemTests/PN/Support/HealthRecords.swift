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
