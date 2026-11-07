import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// C101 (EI 1.6, 1.7; ARCHITECTURE 4.2): an account's store and its Keychain item are one custody unit, so a store
/// directory that turns up under another account's registry entry (a restore into the wrong folder, a hand-made
/// transfer, two accounts' folders exchanged) is refused by every member before any use, and nothing of either account
/// is rewritten or deleted. On the in-process `HostRig`, whose members share the root's keychain file as processes do;
/// every reading follows a settle of the rig.
@Suite(.scratchDirectory)
struct AccountStoreSwapSystemTests {
    /// Two accounts are signed in and publish their device keys; while no member runs, their `accounts/<key>`
    /// directories are exchanged. The relaunched agent, then the app, find each account's Keychain item naming the
    /// other store: both report `keyMissing(mismatched(otherStore))` and are blocked by custody for each account, the
    /// agent shows a `storeIntegrity.keyMissing` notice for each account, neither member owns either account, the
    /// server receives no request with either account's access token, and both stores and the shared keychain are
    /// byte-identical afterwards.
    @Test
    func swappedAccountStoreRefused() async throws {
        try await HostRig.with(named: "store-swap") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let agent = try await rig.launch(.agent)
            let first = try await rig.signIn("swapfirst", through: agent)
            let second = try await rig.signIn("swapsecond", through: agent)
            let accounts = [first, second]
            for account in accounts {
                _ = try await agent.waitForOwning(account.key)
            }
            try await rig.time.settle()
            let published = accounts.map { account in rig.model.devices(of: account.user.userId).first { $0.id == account.user.deviceId }?.hasKeys }
            try await agent.quit()
            let swap = StoreSwap(root: rig.root, first: first.key, second: second.key)
            try swap.exchange()
            let storesBefore = try swap.storeDigests()
            let keychainBefore = try RootFiles.digests(of: [StoreSwap.keychainFile], in: rig.root)
            let center = CenterRecords(file: rig.root.appending(path: "notification-center.jsonl", directoryHint: .notDirectory))
            let mark = rig.server.exchanges.count

            // Act
            let relaunched = try await rig.launch(.agent)
            try await rig.time.settle()
            try await rig.time.advance(by: PresentationReconciler.coalescing)
            try await rig.time.settle()
            let notices = try accounts.map { account in
                try center.healthNotices().filter { notice in
                    guard case .healthNotice(let tag) = notice.add.request.marker else {
                        return false
                    }
                    return notice.problem == "storeIntegrity.keyMissing" && tag.scope == .account(account.key)
                }.count
            }
            let app = try await rig.launch(.app)
            try await rig.time.settle()
            try await app.quit()
            try await relaunched.quit()
            let members = [relaunched, app]
            let blocked = accounts.map { account in
                members.map { member in member.ownership(of: account.key).contains { event in
                    event.state == "observing" && (event.reason.map { $0.contains("blocked(") && $0.contains("custody") } ?? false)
                } }
            }
            let mismatched = accounts.map { account in
                members.map { member in SwapHealth.texts(of: account.key, in: member).contains { $0.contains("otherStore") } }
            }
            let owned = accounts.flatMap { account in members.flatMap { $0.ownership(of: account.key) } }.filter { $0.state == "owning" }
            let tokens = accounts.map { ServerCaller.bearer($0.user.accessToken) }
            let credentialed = rig.server.exchanges.dropFirst(mark).filter { tokens.contains($0.request.caller) }
            let storesAfter = try swap.storeDigests()
            let keychainAfter = try RootFiles.digests(of: [StoreSwap.keychainFile], in: rig.root)

            // Assert
            #expect(published == [true, true])
            #expect(notices == [1, 1])
            #expect(blocked == [[true, true], [true, true]])
            #expect(mismatched == [[true, true], [true, true]])
            #expect(owned.isEmpty)
            #expect(credentialed.isEmpty)
            #expect(storesBefore.count == 2 && storesBefore.values.allSatisfy { !$0.isEmpty })
            #expect(storesAfter == storesBefore)
            #expect(!keychainBefore.isEmpty)
            #expect(keychainAfter == keychainBefore)
        }
    }
}

/// The `health` events of a member.
enum SwapHealth {
    /// The `health` events `member` wrote for `account`, as their text.
    static func texts(of account: AccountKey, in member: some HostEndpoint) -> [String] {
        member.events(named: "health").compactMap { event in
            guard (try? event.data.decode(String.self, at: "account")) == account.rawValue else {
                return nil
            }
            return try? event.data.decode(String.self, at: "health")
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
