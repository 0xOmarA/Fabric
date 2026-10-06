import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricWork
import Foundation

/// A walk through every inconsistent configuration of EI 1.26 on tuwunel (C71): the other device (or an
/// interrupted Fabric operation) creates each configuration, Fabric's verdict is read from a fresh mirror of the
/// server, and the verdict's own repair is performed, again and again until the verdict is `consistent` (or names
/// no repair); then the checker judges the server with the default key the user knows.
struct ConfigurationTour: Sendable {
    /// The scenario.
    let scenario: IdentityScenario
    /// The recovery key of the current default key, as the user knows it.
    let knownDefault = Recorded<RecoveryKeyText>()

    /// One configuration: the verdict it produced, the verdicts the repairs went through, and the result.
    func visit(_ name: String, create: () async throws -> Void) async throws -> VisitedConfiguration {
        try await create()
        let first = try await scenario.verdict()
        var seen = [first]
        var verdict = first
        for _ in 0..<Self.repairLimit {
            guard try await repair(verdict.repair) else {
                break
            }
            verdict = try await scenario.verdict()
            seen.append(verdict)
        }
        let key = try knownDefault.all.last.map { try IdentityScenario.base64(of: $0) }
        let report = try await scenario.checker.check(keys: key.map { [$0] } ?? [])
        return VisitedConfiguration(name: name, verdicts: seen, report: report)
    }

    /// Performs `repair`; returns whether there was one to perform.
    private func repair(_ repair: ConfigurationRepair) async throws -> Bool {
        let device = scenario.device
        switch repair {
        case .wait, .none:
            return false
        case .setupRecovery:
            let setup = try PreparedIdentityOperation.setupRecovery(.random)
            try await expectSuccess(try await scenario.settled(try await device.perform(setup)), "setupRecovery")
            if let key = setup.recoveryKey {
                knownDefault.record(key)
            }
        case .reencryptUnderDefault, .storeHeldSecrets:
            let unlocked = try await scenario.unlock(try currentDefault())
            try await expectSuccess(try await scenario.settled(try await device.perform(.reencryptUnderDefault(unlocked))), "changeRecoveryKey")
        case .adoptBackupKeyOrResetBackup, .enterRecoveryKeyOrResetBackup:
            let unlocked = try await scenario.unlock(try currentDefault())
            try await expectSuccess(try await scenario.settled(try await device.perform(.adoptIdentity(unlocked))), "adoptIdentity")
        case .resumeOperation(let operation):
            try await expectSuccess(try await scenario.settled(OperationRun(id: operation, outcome: try await device.drive(operation))), "resume")
        case .dropStaleKeysAndReverify(let usages):
            let operations = IdentityOperations(kinds: device.kinds)
            let own = device.own
            try await device.write { txn throws(StoreFailure) in _ = try operations.dropStalePrivateKeys(usages, of: own, in: &txn) }
        case .removeOtherCopies(let secret, let keyIds):
            let removal = PreparedIdentityOperation.removeOtherCopies(of: secret, under: keyIds)
            try await expectSuccess(try await scenario.settled(try await device.perform(removal)), "removeOtherCopies")
        }
        return true
    }

    /// The recovery key of the current default key.
    private func currentDefault() throws -> RecoveryKeyText {
        guard let key = knownDefault.all.last else {
            throw IdentitySetupError.noRecoveryKey
        }
        return key
    }

    /// Fails unless an operation succeeded.
    private func expectSuccess(_ outcome: IntentOutcome, _ what: String) async throws {
        guard case .succeeded = outcome else {
            throw IdentitySetupError.operationDidNotSucceed(what, String(describing: outcome))
        }
    }

    /// The most repairs one configuration may take.
    private static let repairLimit = 6
}

/// One visited configuration.
struct VisitedConfiguration: Sendable {
    /// Its name.
    let name: String
    /// The verdict it produced, then the verdict after each repair.
    let verdicts: [CryptoConfigurationVerdict]
    /// The checker's report at the end.
    let report: CheckerReport

    /// The verdict the configuration produced.
    var first: CryptoConfigurationVerdict? { verdicts.first }

    /// The verdict the repairs ended at.
    var last: CryptoConfigurationVerdict? { verdicts.last }
}

/// The other device's configuration changes.
extension IdentityScenario {
    /// The driver's new secret-storage key: its ID, key (unpadded Base64), recovery key and description.
    func driverKey() async throws -> DriverKey {
        let result = try await driver.send("new_secret_storage_key")
        return DriverKey(
            id: try result.decode(String.self, at: "key_id"), key: try result.decode(String.self, at: "key"),
            recoveryKey: RecoveryKeyText(try result.decode(String.self, at: "recovery_key")), description: try result.member("description").value())
    }

    /// The driver writes `content` as account data `type`.
    func driverPut(_ type: String, _ content: JSONValue) async throws {
        try await driver.send("put_account_data", ["type": .string(type), "content": content])
    }

    /// The driver stores `secret` (unpadded Base64) as `name` under `key`, merged into or replacing the document.
    func driverStore(_ name: String, secret: String, under key: DriverKey, mode: String) async throws {
        try await driver.send(
            "store_secret",
            ["name": .string(name), "key_id": .string(key.id), "key": .string(key.key), "secret": .string(secret), "mode": .string(mode)])
    }

    /// The driver creates a backup version it did not sign and returns its private key (unpadded Base64).
    func driverBackup() async throws -> String {
        try await driver.send("create_backup").decode(String.self, at: "private_key")
    }
}

/// A key the driver made.
struct DriverKey: Sendable {
    /// Its ID.
    let id: String
    /// The key, unpadded Base64.
    let key: String
    /// Its recovery key text.
    let recoveryKey: RecoveryKeyText
    /// Its description content.
    let description: JSONValue
}
