import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricWork
import Foundation
import Testing

/// The account crypto configuration verdict on tuwunel (EI 1.26, C71): one verdict per configuration, one repair
/// per verdict, recomputed after each repair, and the independent checker's agreement at the end.
extension IdentityOperationTests {
    /// The other device creates each inconsistent configuration in turn (or a Fabric reset stops after its
    /// upload): Fabric reports exactly that verdict, performs the verdict's own repair until the verdict is
    /// `consistent`, and the checker, given the default key the user knows, finds the server consistent; a backup
    /// the user turned off is reported as such and needs no repair.
    @Test
    func eachInconsistentConfigurationReportsVerdictAndRepairs() async throws {
        // Arrange
        let expected: [String] = [
            "publicKeysNotPublished", "privateKeysMismatchPublished", "noSecretStorage", "secretAlsoEncryptedUnderOtherKeys",
            "crossSigningMissingFromSecretStorage", "secretEncryptedWithNonDefaultKey", "backupUntrusted", "backupKeyMismatchesBackupVersion",
            "backupKeyMissingFromSecretStorage", "backupDisabledByPreference",
        ]

        // Act
        let visited = try await ConfigurationWalk.identityConfigurations() + (try await ConfigurationWalk.storageConfigurations())

        // Assert
        #expect(visited.map(\.name) == expected)
        #expect(visited.map { $0.first.map(VerdictName.of) } == expected)
        for configuration in visited.dropLast() {
            #expect(configuration.last == .consistent, "\(configuration.name): \(configuration.verdicts)")
            #expect(configuration.verdicts.count > 1, "\(configuration.name) needed no repair")
        }
        #expect(visited.last?.verdicts == [.backupDisabledByPreference])
        #expect(visited.allSatisfy { $0.report.consistent }, "\(visited.map { "\($0.name): \($0.report.problems)" })")
    }
}

/// The configurations of the tour, in two accounts.
enum ConfigurationWalk {
    /// An account whose Fabric reset stops after its upload, then whose other device resets.
    static func identityConfigurations() async throws -> [VisitedConfiguration] {
        try await IdentityScenario.with { scenario in
            let tour = ConfigurationTour(scenario: scenario)
            tour.knownDefault.record(try await scenario.establishIdentity().recoveryKey)
            var visited: [VisitedConfiguration] = []
            visited.append(
                try await tour.visit("publicKeysNotPublished") {
                    let reset = try PreparedIdentityOperation.resetIdentity()
                    let rule = CrashScopeRule(name: "e2ee.afterIdentityStep", match: .index(2), action: .fail)
                    let stopped = try await CrashPoints.withRules([rule], world: scenario.device.store.location.paths.directory) { _ in
                        try await scenario.settled(try await scenario.device.perform(reset))
                    }
                    guard stopped == .engineStopped, let key = reset.recoveryKey else {
                        throw IdentitySetupError.operationDidNotSucceed("stopped reset", "did not stop")
                    }
                    tour.knownDefault.record(key)
                })
            visited.append(
                try await tour.visit("privateKeysMismatchPublished") {
                    let reset = try DriverReset(try await scenario.driver.send("full_reset", ["mode": "replace"]))
                    tour.knownDefault.record(try DriverKeys.recoveryKey(ofBase64: reset.key))
                })
            return visited
        }
    }

    /// An account whose Fabric bootstraps without recovery, then whose secret storage and backup the other
    /// device bends.
    static func storageConfigurations() async throws -> [VisitedConfiguration] {
        try await IdentityScenario.with { scenario in
            let tour = ConfigurationTour(scenario: scenario)
            let driverDefault = Recorded<DriverKey>()
            var visited: [VisitedConfiguration] = []
            visited.append(
                try await tour.visit("noSecretStorage") {
                    _ = try await scenario.settled(try await scenario.device.perform(try PreparedIdentityOperation.bootstrapCrossSigning()))
                })
            visited.append(
                try await tour.visit("secretAlsoEncryptedUnderOtherKeys") {
                    try await scenario.driverStore("m.cross_signing.master", secret: randomSecret(), under: try await scenario.driverKey(), mode: "merge")
                })
            visited.append(
                try await tour.visit("crossSigningMissingFromSecretStorage") {
                    try await scenario.driverPut("m.cross_signing.self_signing", .object(JSONObject()))
                })
            visited.append(
                try await tour.visit("secretEncryptedWithNonDefaultKey") {
                    let key = try await scenario.driverKey()
                    try await scenario.driver.send("describe_key", ["key_id": .string(key.id), "description": key.description])
                    try await scenario.driver.send("set_default", ["key_id": .string(key.id)])
                    driverDefault.record(key)
                    tour.knownDefault.record(key.recoveryKey)
                })
            visited.append(
                try await tour.visit("backupUntrusted") {
                    let key = try requireKey(driverDefault)
                    try await scenario.driverStore("m.megolm_backup.v1", secret: try await scenario.driverBackup(), under: key, mode: "merge")
                })
            visited.append(
                try await tour.visit("backupKeyMismatchesBackupVersion") {
                    let key = try requireKey(driverDefault)
                    try await scenario.driverStore("m.megolm_backup.v1", secret: try await scenario.driverBackup(), under: key, mode: "replace")
                })
            visited.append(
                try await tour.visit("backupKeyMissingFromSecretStorage") {
                    try await scenario.driverPut("m.megolm_backup.v1", .object(JSONObject()))
                })
            visited.append(
                try await tour.visit("backupDisabledByPreference") {
                    try await scenario.driverPut("m.key_backup", ["enabled": false])
                })
            return visited
        }
    }

    /// 32 random bytes as unpadded Base64: a secret no published key derives from.
    private static func randomSecret() -> String {
        Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    /// The driver's default key recorded earlier in the tour.
    private static func requireKey(_ recorded: Recorded<DriverKey>) throws -> DriverKey {
        guard let key = recorded.first else {
            throw IdentitySetupError.noRecoveryKey
        }
        return key
    }
}

/// A verdict's case name, for comparing verdicts whose key IDs a test cannot know in advance.
enum VerdictName {
    /// The case name of `verdict`.
    static func of(_ verdict: CryptoConfigurationVerdict) -> String {
        switch verdict {
        case .loading: "loading"
        case .consistent: "consistent"
        case .noSecretStorage: "noSecretStorage"
        case .secretEncryptedWithNonDefaultKey: "secretEncryptedWithNonDefaultKey"
        case .crossSigningMissingFromSecretStorage: "crossSigningMissingFromSecretStorage"
        case .backupKeyMissingFromSecretStorage: "backupKeyMissingFromSecretStorage"
        case .backupKeyMismatchesBackupVersion: "backupKeyMismatchesBackupVersion"
        case .backupKeyNotHeld: "backupKeyNotHeld"
        case .publicKeysNotPublished: "publicKeysNotPublished"
        case .privateKeysMismatchPublished: "privateKeysMismatchPublished"
        case .secretAlsoEncryptedUnderOtherKeys: "secretAlsoEncryptedUnderOtherKeys"
        case .backupUntrusted: "backupUntrusted"
        case .backupDisabledByPreference: "backupDisabledByPreference"
        }
    }
}
