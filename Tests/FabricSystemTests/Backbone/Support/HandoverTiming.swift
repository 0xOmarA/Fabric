import FabricCore
import FabricTestHarness
import Foundation

/// When a handover waited for a flowing response: the response's completion and the app's owning, both seen by the
/// test polling the proxy's log and the app's events every 10 ms. The proxy marks a response finished only after its
/// handler wrote the last byte, so an owning seen a few milliseconds before that reads as a small negative time; that
/// the agent finished the response rather than the app asking for it again is what the count of full-size answers shows.
struct HandoverTiming {
    /// The time from the completion to the owning.
    let afterCompletion: Duration

    /// Measures the handover after log entry `response`.
    static func measure(response: Int, scenario: SystemScenario, app: SystemHost, account: AccountKey) async throws -> HandoverTiming {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(120)
        var completed: ContinuousClock.Instant?
        var owned: ContinuousClock.Instant?
        while clock.now < deadline, completed == nil || owned == nil {
            if owned == nil, app.ownership(of: account).contains(where: { $0.state == "owning" }) {
                owned = clock.now
            }
            if completed == nil, try await scenario.proxy.log(since: response).first(where: { $0.index == response })?.progress == .finished {
                completed = clock.now
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let completed, let owned else {
            throw HarnessFailure.timedOut(what: "the flowing response to complete and the app to own")
        }
        return HandoverTiming(afterCompletion: completed.duration(to: owned))
    }
}
