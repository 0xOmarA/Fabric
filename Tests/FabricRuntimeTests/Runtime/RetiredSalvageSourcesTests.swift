import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// What the owner's `e2ee.salvageRetired` is built from (EI 1.11; run-17 CR-LIFECYCLE): the user's retired stores as
/// `RuntimeSalvageSources` reads them from the registry, with whether each gives its verified pins, and the chunk size
/// an environment that names none passes on.
@Suite(.scratchDirectory)
struct RetiredSalvageSourcesTests {
    /// One retired row of the user per retirement reason a transition writes, each with its store on disk: a store
    /// retired `copiedFromAnotherMac` gives its sessions only (its pins are another Mac's evidence); a rolled-back,
    /// revoked or conflicting store gives its pins too; a store whose key was lost or whose file went missing is no source
    /// at all. (`replacedAtUpgrade` is written only by the registry's joint replacement; the upgrade crash matrix
    /// salvages such a guest store.)
    @Test func everyRetirementReasonMapsToTheSalvageItGives() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make()
        var keys: [String: AccountKey] = [:]
        for (name, reason) in Self.reasons {
            keys[name] = try await Self.retiredRow(retired: reason, in: unit)
        }

        // Act
        let retired = try await RetiredStores.of(user: Self.user, on: try HomeserverURL(validating: Self.homeserver), in: unit.registry, paths: unit.paths)
        let sources = RuntimeSalvageSources(retired: retired, environment: unit.environment).sources
        let pins = Dictionary(uniqueKeysWithValues: keys.compactMap { name, key in
            sources.first { $0.account == key }.map { (name, "\($0.pins)") }
        })

        // Assert
        #expect(
            pins == [
                "copiedFromAnotherMac": "notCopied", "rolledBack": "copied", "deviceRevoked": "copied", "storeIdentityConflict": "copied",
            ])
        #expect(sources.count == 4)
    }

    /// An environment built as every composition root builds it, naming no chunk, salvages 500 sessions per transaction.
    @Test func environmentNamingNoChunkSalvagesFiveHundredSessionsPerTransaction() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make()

        // Act
        let chunk = unit.environment.salvageChunk

        // Assert
        #expect(chunk == SalvageChunkSize(sessions: 500))
    }

    /// The user every row belongs to.
    private static let user = try! UserId("@alice:fabric.test")
    /// Their homeserver.
    private static let homeserver = "https://silent.invalid"
    /// Every retirement reason a transition writes, by name.
    private static let reasons: [(String, RetirementReason)] = [
        ("copiedFromAnotherMac", .copiedFromAnotherMac), ("rolledBack", .rolledBack(.keychainAhead)), ("deviceRevoked", .deviceRevoked(.hardLogout)),
        ("sealingKeyLost", .sealingKeyLost), ("storeMissing", .storeMissing), ("storeIdentityConflict", .storeIdentityConflict),
    ]

    /// A row of the user retired for `reason`, with a store file on disk; returns its key.
    private static func retiredRow(retired reason: RetirementReason, in unit: RuntimeUnit) async throws -> AccountKey {
        let account = try AccountKey(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
        let row = try await unit.registry.create(
            NewRegistration(
                key: account, userId: user, deviceId: try DeviceId("D\(account.rawValue.prefix(6).uppercased())"),
                homeserver: try HomeserverURL(validating: homeserver), access: .member, replaces: .original, signIn: .password))
        guard case .applied(let creating) = try await unit.registry.transition(account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied(let active) = try await unit.registry.transition(account, from: creating.sequence, to: .active),
            case .applied = try await unit.registry.transition(account, from: active.sequence, to: .retired(reason))
        else {
            throw RuntimeUnitError.registry
        }
        let store = StoreLocation(root: unit.paths, account: account).paths
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try Data([1]).write(to: store.store)
        return account
    }
}
