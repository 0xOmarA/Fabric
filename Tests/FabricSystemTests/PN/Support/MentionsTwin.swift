import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

// What is left of the PN-S25 twin support once PN-S25 moved to the in-process rig: the decrypted-event wait that the
// opt-in app-role suite (`AppRoleGuiTests`, on `SystemScenario`) still uses.

extension SystemScenario {
    /// Waits until every one of `events` is decrypted in `account`'s store, read through `host` now and after every pass
    /// the host reports ended (`readAfterEachPass`): the batch that brings an event's key decrypts it.
    func waitForDecrypted(_ events: [EventId], account: SystemAccount, through host: SystemHost) async throws {
        _ = try await host.readAfterEachPass { () async throws -> Void? in
            let states = (try? await host.eventStates(events, account: account.key)) ?? []
            return states.count == events.count && states.allSatisfy { $0.body != nil } ? () : nil
        }
    }
}
