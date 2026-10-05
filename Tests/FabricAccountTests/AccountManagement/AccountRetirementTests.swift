import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// Retirement and the retired stores a new device salvages (EI 1.7, 1.11, 1.12; C30, C59).
@Suite(.scratchDirectory)
struct AccountRetirementTests {
    /// The agent retires an active account from its own custody verdict: the registry records the reason and
    /// the store's bytes and the sealing-key item stay exactly as they were; a second retirement is not written.
    @Test func retirementRecordsTheReasonAndLeavesStoreAndItemUntouched() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        let registry = try await fixture.activeRegistry(as: .agent)
        let storeBefore = try fixture.storeDigest()
        let itemBefore = fixture.keychain.value(of: fixture.item)
        let retirement = AccountRetirement(registry: registry)

        // Act
        let first = try await retirement.retire(fixture.account, reason: .copiedFromAnotherMac)
        let second = try await retirement.retire(fixture.account, reason: .rolledBack(.keychainAhead))

        // Assert
        guard case .retired(let row) = first else {
            Issue.record("the account was not retired: \(first)")
            return
        }
        #expect(row.stage == .retired(.copiedFromAnotherMac))
        #expect(second == .alreadyRetired(.copiedFromAnotherMac))
        #expect(try fixture.storeDigest() == storeBefore)
        #expect(fixture.keychain.value(of: fixture.item) == itemBefore)
        #expect(try await fixture.registryRow(registry).deviceId == DeviceId("ALICEDEVICE"))
    }

    /// The agent may not retire a soft-logged-out account (the app's continuity check does), and nothing is
    /// written when it tries.
    @Test func agentCannotRetireASoftLoggedOutAccount() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        let app = try await fixture.activeRegistry(as: .app)
        let row = try await fixture.registryRow(app)
        _ = try await app.transition(fixture.account, from: row.sequence, to: .softLoggedOut(.serverRequested))
        let agent = try await fixture.activeRegistry(as: .agent)

        // Act
        let refusal = await #expect(throws: RegistryFailure.self) {
            try await AccountRetirement(registry: agent).retire(fixture.account, reason: .deviceRevoked(.keysMissingAfterReauth))
        }

        // Assert
        guard case .forbidden(let change) = refusal else {
            Issue.record("expected a refusal, got \(String(describing: refusal))")
            return
        }
        #expect(change.writer == .agent)
        #expect(try await fixture.registryRow(app).stage == .softLoggedOut(.serverRequested))
    }

    /// A new device of the user salvages the retired stores that still hold a store and a readable key, and is
    /// offered the old devices other than its own; other users' and other homeservers' accounts are not listed.
    @Test func salvageSourcesKeepStoresWithReadableKeysOnly() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        let registry = try await fixture.activeRegistry(as: .app)
        let user = try UserId("@alice:example.org")
        let homeserver = try HomeserverURL(validating: "https://example.org")
        try await Self.retire(fixture.account, .deviceRevoked(.hardLogout), in: registry)
        let lost = try await Self.register("1111111111111111111111111111aaaa", user: user, device: "LOSTKEY", homeserver: homeserver, in: registry)
        try await Self.retire(lost, .sealingKeyLost, in: registry)
        let elsewhere = try await Self.register(
            "2222222222222222222222222222bbbb", user: user, device: "ELSEWHERE", homeserver: try HomeserverURL(validating: "https://other.example"),
            in: registry)
        try await Self.retire(elsewhere, .storeMissing, in: registry)

        // Act
        let retired = try await RetiredStores.of(user: user, on: homeserver, in: registry, paths: fixture.paths)

        // Assert
        #expect(retired.accounts.map(\.row.key) == [fixture.account, lost])
        #expect(retired.salvageSources.map(\.row.key) == [fixture.account])
        #expect(retired.accounts.map(\.store) == [.present, .absent])
        #expect(retired.devices(except: try DeviceId("LOSTKEY")) == [try DeviceId("ALICEDEVICE")])
    }

    /// Registers an account at `active`.
    private static func register(
        _ key: String, user: UserId, device: String, homeserver: HomeserverURL, in registry: AccountRegistry
    ) async throws -> AccountKey {
        let account = try AccountKey(key)
        let row = try await registry.create(NewRegistration(key: account, userId: user, deviceId: try DeviceId(device), homeserver: homeserver))
        guard case .applied(let creating) = try await registry.transition(account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied = try await registry.transition(account, from: creating.sequence, to: .active)
        else {
            throw FixtureError.registrySetup
        }
        return account
    }

    /// Retires `account` for `reason`.
    private static func retire(_ account: AccountKey, _ reason: RetirementReason, in registry: AccountRegistry) async throws {
        guard case .retired = try await AccountRetirement(registry: registry).retire(account, reason: reason) else {
            throw FixtureError.registrySetup
        }
    }
}
