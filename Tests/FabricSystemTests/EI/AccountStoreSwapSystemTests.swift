import FabricCore
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// C101 (EI 1.6, 1.7; ARCHITECTURE 4.2): an account's store and its Keychain item are one custody unit, so a store
/// directory that turns up under another account's registry entry (a restore into the wrong folder, a hand-made
/// transfer, two accounts' folders exchanged) is refused by every process before any use, and nothing of either
/// account is rewritten or deleted.
@Suite(.serialized, .scratchDirectory)
struct AccountStoreSwapSystemTests {
    /// Two accounts are signed in and publish their device keys; while no host runs, their `accounts/<key>` directories
    /// are exchanged. The relaunched agent, then the app, find each account's Keychain item naming the other store:
    /// both report `keyMissing(mismatched(otherStore))`, the agent shows a `storeIntegrity.keyMissing` notice for each
    /// account, neither process owns either account, the proxy sees no request with either account's access token, and
    /// both stores and the shared keychain are byte-identical afterwards.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func swappedAccountStoreRefused() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let first = try await scenario.signIn("swapfirst", through: agent)
            let second = try await scenario.signIn("swapsecond", through: agent)
            let accounts = [first, second]
            for account in accounts {
                try await agent.waitForOwning(account.key)
                try await scenario.waitForDeviceKeys(of: account)
            }
            try await agent.quit()
            let swap = StoreSwap(root: scenario.root, first: first.key, second: second.key)
            try swap.exchange()
            let storesBefore = try swap.storeDigests()
            let keychainBefore = try RootFiles.digests(of: [StoreSwap.keychainFile], in: scenario.root)
            let center = CenterRecords(file: scenario.center)
            let mark = try await scenario.logMark()

            // Act
            let relaunched = try await scenario.launch(.agent)
            var notices: [HealthNoticeAdd] = []
            for account in accounts {
                try await relaunched.waitForBlocked(account.key, by: "custody")
                try await relaunched.waitForHealth("otherStore", of: account.key)
                notices.append(try await center.waitForHealthNotice("storeIntegrity.keyMissing", of: account.key))
            }
            let app = try await scenario.launch(.app)
            for account in accounts {
                try await app.waitForBlocked(account.key, by: "custody")
                try await app.waitForHealth("otherStore", of: account.key)
            }
            try await app.quit()
            try await relaunched.quit()
            let owned = accounts.flatMap { relaunched.ownership(of: $0.key) + app.ownership(of: $0.key) }.filter { $0.state == "owning" }
            let tokens = Set(accounts.map(\.user.accessToken))
            let credentialed = try await scenario.proxy.log(since: mark).filter { entry in
                entry.accessToken.map { tokens.contains($0) } ?? false
            }
            let storesAfter = try swap.storeDigests()
            let keychainAfter = try RootFiles.digests(of: [StoreSwap.keychainFile], in: scenario.root)

            // Assert
            #expect(notices.count == 2)
            #expect(owned.isEmpty)
            #expect(credentialed.isEmpty)
            #expect(storesBefore.count == 2 && storesBefore.values.allSatisfy { !$0.isEmpty })
            #expect(storesAfter == storesBefore)
            #expect(!keychainBefore.isEmpty)
            #expect(keychainAfter == keychainBefore)
        }
    }
}

/// Two accounts' directories under a test root, exchanged while no host runs, and the bytes of their stores.
private struct StoreSwap {
    /// The shared keychain file every host of the root reads (`HostKeychain`).
    static let keychainFile = "host-keychain.json"
    /// The store's files: the database and its write-ahead log (the shared-memory index is rebuilt by any reader and
    /// is no part of the store's content).
    static let storeFiles = ["store.sqlite", "store.sqlite-wal"]

    /// The root's `accounts/` folder.
    let accounts: URL
    /// One account.
    let first: AccountKey
    /// The other.
    let second: AccountKey

    /// The two accounts of the root at `root`.
    init(root: URL, first: AccountKey, second: AccountKey) {
        accounts = root.appending(path: "accounts", directoryHint: .isDirectory)
        self.first = first
        self.second = second
    }

    /// Exchanges the two accounts' directories with three renames inside `accounts/`, so each account's registry
    /// entry and Keychain item now meet the other account's store.
    func exchange() throws {
        let parked = accounts.appending(path: "swap-\(first.rawValue)", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: directory(of: first), to: parked)
        try FileManager.default.moveItem(at: directory(of: second), to: directory(of: first))
        try FileManager.default.moveItem(at: parked, to: directory(of: second))
    }

    /// The digests of the store files in each account's directory, by account directory.
    func storeDigests() throws -> [AccountKey: [String: [UInt8]]] {
        [first: try RootFiles.digests(of: Self.storeFiles, in: directory(of: first)), second: try RootFiles.digests(of: Self.storeFiles, in: directory(of: second))]
    }

    /// `accounts/<key>/`.
    private func directory(of account: AccountKey) -> URL {
        accounts.appending(path: account.rawValue, directoryHint: .isDirectory)
    }
}

extension CenterRecords {
    /// Waits for a health notice of `account`'s scope whose problem code is exactly `problem`; returns it.
    fileprivate func waitForHealthNotice(_ problem: String, of account: AccountKey) async throws -> HealthNoticeAdd {
        try await eventuallyFinds("a \(problem) health notice of the account", timeout: .seconds(90), interval: .milliseconds(200)) {
            try healthNotices().first { notice in
                guard case .healthNotice(let tag) = notice.add.request.marker else {
                    return false
                }
                return notice.problem == problem && tag.scope == .account(account)
            }
        }
    }
}
