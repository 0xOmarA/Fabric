import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricWork
import Foundation
import Testing

/// Another device changes the recovery key (the default secret-storage key) while Fabric writes under the default it
/// read when it started (EI 1.26, 1.27; the audit's S-4), against tuwunel through the scenario's sender. Turning backup on
/// and Finish Setting Up's repair read the default once, at step 1; a key written under the old default afterwards is one
/// a new device entering the new recovery key never opens. Both now read the default again before deciding they are done
/// and end `concurrentRecoveryKeyChange` when it changed. Before, both ended `succeeded`.
extension IdentityOperationTests {
    /// Turning backup on: just before Fabric writes the backup key under the default, another device makes its own key
    /// the default. Fabric's read-back finds the default changed and ends `concurrentRecoveryKeyChange`, and does not turn
    /// the backup preference on.
    @Test
    func turningBackupOnEndsWhenTheDefaultKeyChangedMeanwhile() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let unlocked = try await scenario.unlock(identity.recoveryKey)
            let device = scenario.device
            let theirs = Recorded<String>()
            device.sender.before(RequestMatch(.setAccountData, targetContains: "m.megolm_backup.v1")) {
                theirs.record(try await Self.otherDeviceMakesItsKeyTheDefault(in: scenario))
            }
            let mark = device.sender.requests.count

            // Act
            let run = try await device.perform(try PreparedIdentityOperation.enableBackup(defaultKey: unlocked))
            _ = try await scenario.settled(run)
            let status = try await device.status(run.id)
            let pointer = try await scenario.accountData("m.secret_storage.default_key")

            // Assert
            let other = try #require(theirs.first)
            #expect(status == .ended(.concurrentRecoveryKeyChange))
            #expect(pointer?["key"] == .string(other))
            #expect(scenario.fabricWrites(to: "m.key_backup", since: mark).isEmpty)
            #expect(device.sender.hookFailures == [])
        }
    }

    /// Finish Setting Up's repair (`changeRecoveryKey(.currentDefault)`): just after Fabric reads the backup version for
    /// its decision, another device makes its own key the default. Fabric ends `concurrentRecoveryKeyChange` and writes no
    /// secret.
    @Test
    func aRepairEndsWhenTheDefaultKeyChangedMeanwhile() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let unlocked = try await scenario.unlock(identity.recoveryKey)
            let device = scenario.device
            let theirs = Recorded<String>()
            device.sender.after(RequestMatch(.getRoomKeysVersionCurrent)) {
                theirs.record(try await Self.otherDeviceMakesItsKeyTheDefault(in: scenario))
            }
            let mark = device.sender.requests.count

            // Act
            let stored = try await scenario.journal(PreparedIdentityOperation.reencryptUnderDefault(unlocked), on: device)

            // Assert
            _ = try #require(theirs.first)
            #expect(stored.status == .ended(.concurrentRecoveryKeyChange))
            #expect(scenario.fabricWrites(to: "m.cross_signing.master", since: mark).isEmpty)
            #expect(device.sender.hookFailures == [])
        }
    }

    /// Another device creates a secret-storage key, describes it and makes it the default; returns its key ID.
    static func otherDeviceMakesItsKeyTheDefault(in scenario: IdentityScenario) async throws -> String {
        let key = try await scenario.driver.send("new_secret_storage_key")
        try await scenario.driver.send("describe_key", ["key_id": try key.member("key_id").value(), "description": try key.member("description").value()])
        try await scenario.driver.send("set_default", ["key_id": try key.member("key_id").value()])
        return try key.decode(String.self, at: "key_id")
    }
}
