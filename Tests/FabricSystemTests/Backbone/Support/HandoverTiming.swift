import FabricCore
import FabricTestHarness
import Foundation

/// When a handover waited for a flowing response: the response's completion and the app's owning, both seen by the
/// test polling every 10 ms. The budget counts from the completion as backbone 9.1 and PN 1.3.3 define it: the
/// download and every segment, since the yielding owner finishes the response through its final position before it
/// releases (backbone 3.3), so the agent's applying of a large response is not part of the 300 ms. The completion is
/// the first poll at which the stored position, read through the app's readers, has moved off the response's `since`:
/// only the response's final segment writes the position (backbone 2.2), and no other request of the account is in
/// flight while it is applied. That the agent finished the response rather than the app asking for it again is what
/// the count of full-size answers shows.
struct HandoverTiming {
    /// The time from the completion to the owning.
    let afterCompletion: Duration

    /// Measures the handover after log entry `response`, which `agent` is receiving: its `since` is read through the
    /// agent while the proxy still shows the response in flight, so the read precedes the response's final segment.
    static func measure(
        response: Int, from agent: SystemHost, scenario: SystemScenario, app: SystemHost, account: AccountKey
    ) async throws -> HandoverTiming {
        let since = try await agent.syncToken(of: account)
        guard let since else {
            throw HarnessFailure.malformed(what: "the flowing response's since", reason: "the agent stores no position")
        }
        guard try await isInFlight(response, scenario: scenario) else {
            throw HarnessFailure.malformed(what: "the flowing response's since", reason: "the response finished before its since was read")
        }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(120)
        var completed: ContinuousClock.Instant?
        var owned: ContinuousClock.Instant?
        while clock.now < deadline, completed == nil || owned == nil {
            if owned == nil, app.ownership(of: account).contains(where: { $0.state == "owning" }) {
                owned = clock.now
            }
            if completed == nil, let stored = try await app.syncToken(of: account), stored != since {
                completed = clock.now
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let completed, let owned else {
            throw HarnessFailure.timedOut(what: "the flowing response to be applied and the app to own")
        }
        return HandoverTiming(afterCompletion: completed.duration(to: owned))
    }

    /// Whether the proxy still shows log entry `response` in flight.
    private static func isInFlight(_ response: Int, scenario: SystemScenario) async throws -> Bool {
        try await scenario.proxy.log(since: response).first(where: { $0.index == response })?.progress == .inFlight
    }
}
