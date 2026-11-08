import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// Account preparation for the system scenarios that still run on tuwunel (`SystemScenario`): a user registered at the
/// server and signed in through a host, and the waits for its first batch and for placed events, each woken by the
/// host's reports of the passes that commit what it waits for. The PN suites on `HostRig` prepare accounts in the
/// server model instead.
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

    /// Waits until `account`'s store, read through `host`, holds a sync position: the store is read now and after every
    /// pass the host reports ended (`readAfterEachPass`), since the first batch commits inside a sync batch's pass.
    func waitForFirstBatch(of account: SystemAccount, through host: SystemHost) async throws {
        _ = try await host.readAfterEachPass { try await host.syncToken(of: account.key) }
    }

    /// Waits until `event` is placed in `account`'s main sequence, read through `host`: the ledger evaluated it in the
    /// same transaction (PN 1.7.3), so its notification decision is committed. The sync batch that carries an event
    /// places it, so the store is read now and after every pass the host reports ended (`readAfterEachPass`).
    func waitForPlaced(_ events: [EventId], account: SystemAccount, through host: SystemHost) async throws {
        _ = try await host.readAfterEachPass { () async throws -> Void? in
            let states = (try? await host.eventStates(events, account: account.key)) ?? []
            return states.count == events.count && states.allSatisfy { $0.placements >= 1 } ? () : nil
        }
    }
}

extension HostEndpoint {
    /// The first value `read` returns, read once now and again each time the host reports the end of a sync batch or
    /// of a reconciler pass (its `activity` events, PN 4.4). What these waits look for is committed by one of those
    /// passes (a batch places and decrypts what it carries, a reconciler pass posts what it decided), so each read
    /// follows a pass and none follows a timer; a host that ends before `read` finds its value fails the wait.
    func readAfterEachPass<Value>(_ read: () async throws -> Value?) async throws -> Value {
        var ended = events(named: "activity").filter { Self.endsAPass($0.data) }.count
        while true {
            if let value = try await read() {
                return value
            }
            var seen = 0
            _ = try await next(event: "activity") { data in
                guard Self.endsAPass(data) else {
                    return false
                }
                seen += 1
                return seen > ended
            }
            ended = seen
        }
    }

    /// Whether `data` is an `activity` event's end of a sync batch or of a reconciler pass.
    private static func endsAPass(_ data: JSONView) -> Bool {
        let work = try? data.decode(String.self, at: "work")
        return (work == "syncBatch" || work == "reconcilerPass") && (try? data.decode(String.self, at: "state")) == "ended"
    }
}
