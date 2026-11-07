import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

// What is left of the PN-S25 twin support once PN-S25 moved to the in-process rig: the decrypted-event wait that
// `SystemScenario` suites outside PN still use (the identity operations and the opt-in app-role suites).

extension SystemScenario {
    /// Waits until every one of `events` is decrypted in `account`'s store, read through `host`.
    func waitForDecrypted(_ events: [EventId], account: SystemAccount, through host: SystemHost, timeout: Duration = .seconds(90)) async throws {
        try await eventually("\(events.count) events are decrypted", timeout: timeout, interval: .milliseconds(100)) {
            let states = (try? await host.eventStates(events, account: account.key)) ?? []
            return states.count == events.count && states.allSatisfy { $0.body != nil }
        }
    }
}
