import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// Account preparation for the system scenarios that still run on tuwunel (`SystemScenario`): a user registered at the
/// server and signed in through a host, and the waits for its first batch and for placed events. The PN suites on
/// `HostRig` prepare accounts in the server model instead.
extension SystemScenario {
    /// Registers a user at the server without signing it in anywhere.
    func registerUser(_ prefix: String) async throws -> TestAccount {
        try await instance.registerUser(prefix: prefix)
    }

    /// Signs `user` in as an account of the root through `host` (with the proxy as homeserver) and waits until `host`
    /// owns it and committed its first sync batch.
    func provision(_ user: TestAccount, through host: SystemHost) async throws -> SystemAccount {
        let account = try await host.provision(user, homeserver: homeserver)
        try await host.waitForOwning(account.key)
        try await waitForFirstBatch(of: account, through: host)
        return account
    }

    /// Registers, signs in and waits for the first batch: the common start of a scenario.
    func signedIn(_ prefix: String, through host: SystemHost) async throws -> SystemAccount {
        try await provision(try await registerUser(prefix), through: host)
    }

    /// Waits until `account`'s store, read through `host`, holds a sync position.
    func waitForFirstBatch(of account: SystemAccount, through host: SystemHost, timeout: Duration = .seconds(90)) async throws {
        try await eventually("the first batch of \(account.user.userID.rawValue) is committed", timeout: timeout, interval: .milliseconds(100)) {
            (try? await host.syncToken(of: account.key)) != nil
        }
    }

    /// Waits until `event` is placed in `account`'s main sequence, read through `host`: the ledger evaluated it in the
    /// same transaction (PN 1.7.3), so its notification decision is committed.
    func waitForPlaced(_ events: [EventId], account: SystemAccount, through host: SystemHost, timeout: Duration = .seconds(90)) async throws {
        try await eventually("\(events.count) events are placed", timeout: timeout, interval: .milliseconds(100)) {
            let states = (try? await host.eventStates(events, account: account.key)) ?? []
            return states.count == events.count && states.allSatisfy { $0.placements >= 1 }
        }
    }
}
