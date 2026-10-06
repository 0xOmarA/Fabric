import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricTestHarness
import FabricWork
import Testing

/// `resetIdentity` and the key backup (EI 1.27 "Identity reset", 1.28 step 12; C71, attack R3-NOTIFICATIONS-06).
extension IdentityOperationTests {
    /// An account with recovery and a backup version Fabric created (its key in secret storage under O), into
    /// which the other device uploads 1,000 keys: the reset carries the backup forward. Afterwards the same
    /// version still holds 1,000 keys and carries the new master's signature, and `m.megolm_backup.v1` under N
    /// opens it with no copy under any other key (the checker, given only N); the reset never asked for a restore
    /// or adopted a version, and sent no version create or delete, only the one signature update.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func resetIdentityCarriesBackupForwardWithoutRestore() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let version = try await scenario.enableBackup(identity)
            let current = try await scenario.driver.send("get_backup_version").member("version")
            let publicKey = try current.member("auth_data").decode(String.self, at: "public_key")
            try await scenario.driver.send(
                "upload_backup_keys", ["version": .string(version.rawValue), "public_key": .string(publicKey), "count": 1000, "room": "!backup:fabric.test"],
                timeout: .seconds(300))
            let callsBefore = scenario.device.jobs.recorded.count
            let mark = scenario.device.sender.requests.count
            let reset = try PreparedIdentityOperation.resetIdentity()

            // Act
            let outcome = try await scenario.settled(try await scenario.device.perform(reset))

            // Assert
            let report = try await scenario.checker.check(keys: [try IdentityScenario.base64(of: try #require(reset.recoveryKey))])
            let sent = scenario.device.sender.requests.dropFirst(mark).map(\.operation)
            #expect(outcome == .succeeded)
            #expect(report.consistent, "\(report.problems)")
            #expect(report.backup == CheckedBackup(version: version.rawValue, count: 1000, signedByMaster: true))
            #expect(report.keyIds["m.megolm_backup.v1"] == [try #require(report.defaultKey)])
            #expect(scenario.device.jobs.recorded.count == callsBefore)
            #expect(!sent.contains(.postRoomKeysVersion))
            #expect(!sent.contains(.deleteRoomKeysVersion))
            #expect(sent.filter { $0 == .putRoomKeysVersion }.count == 1)
        }
    }
}
