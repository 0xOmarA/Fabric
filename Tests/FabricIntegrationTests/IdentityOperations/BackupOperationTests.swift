import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricWork
import Testing

/// `enableBackup` and `resetBackup` against tuwunel with the backup jobs as a double (EI 1.27; the variants with
/// the real jobs are W11.6's).
extension IdentityOperationTests {
    /// `resetBackup` without consent asks the backup jobs to restore the old version and waits on their rows; once
    /// the restore finished it creates a new version signed by the master key, adopts it, writes its key under
    /// the default key in place of the old one, and only then deletes the old version: the server's version is
    /// the new one, the old one is gone, and the checker finds the new version signed and opened by the key in
    /// secret storage.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func resetBackupRestoresFirstThenReplacesKeyAndVersion() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try await scenario.enableBackup(identity)
            let unlocked = try await scenario.unlock(identity.recoveryKey)
            let id = try await scenario.device.start(try PreparedIdentityOperation.resetBackup(.restoreFirst, defaultKey: unlocked))
            let device = scenario.device

            // Act
            async let ended = device.drive(id)
            var restores = device.jobs.restores.makeAsyncIterator()
            let restored = await restores.next()
            try await device.write { txn throws(StoreFailure) in try BackupRows.finishRestore(of: old, in: &txn) }
            let outcome = try await ended

            // Assert
            let current = try await scenario.driver.send("get_backup_version").member("version").decode(String.self, at: "version")
            let oldVersion = try await scenario.instance.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/room_keys/version/\(old.rawValue)"), as: scenario.alice)
            let report = try await scenario.checker.check(keys: [identity.keyBase64])
            #expect(outcome == .succeeded || outcome == .removed)
            #expect(restored == old)
            #expect(current != old.rawValue)
            #expect(device.jobs.recorded.last == .adopted(try BackupVersionID(current)))
            #expect(oldVersion.status == 404)
            #expect(report.consistent, "\(report.problems)")
            #expect(report.backup?.version == current)
        }
    }
    /// C73: a restore of the old version finished before the reset (keys uploaded since then are not in the store):
    /// `resetBackup` without consent still asks for a fresh restore of that version and waits for it before it
    /// creates the new version.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func resetBackupRestoresAgainAfterAnEarlierRestoreFinished() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try await scenario.enableBackup(identity)
            let device = scenario.device
            try await device.write { txn throws(StoreFailure) in try BackupRows.recordFinishedRestore(of: old, in: &txn) }
            let unlocked = try await scenario.unlock(identity.recoveryKey)
            let id = try await device.start(try PreparedIdentityOperation.resetBackup(.restoreFirst, defaultKey: unlocked))
            let restores = device.jobs.restores

            // Act
            async let ended = device.drive(id)
            let restored = try await Deadline.await(.seconds(90), "the reset asks for a restore") { await restores.first { _ in true } }
            try await device.write { txn throws(StoreFailure) in try BackupRows.finishRestore(of: old, in: &txn) }
            let outcome = try await ended

            // Assert
            let current = try await scenario.driver.send("get_backup_version").member("version").decode(String.self, at: "version")
            #expect(restored == old)
            #expect(outcome == .succeeded || outcome == .removed)
            #expect(current != old.rawValue)
        }
    }

    /// C73's ordinary path: the old version holds five keys and this device holds all five, marked as held by that
    /// version (as its upload job leaves them): `resetBackup` without consent restores first, finds nothing only on
    /// the server, and replaces the version without asking: no `consentRequired`, a new version adopted and current
    /// (the test plays the upload job once the new version is adopted, so the reset's wait for it to hold every key
    /// ends).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func resetBackupWhenThisDeviceHoldsEveryServerKeyReplacesWithoutConsent() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try await scenario.enableBackup(identity)
            let device = scenario.device
            try await Self.uploadKeys(5, to: old, in: scenario)
            let room = try RoomId(Self.backupRoom)
            try await device.write { txn throws(StoreFailure) in try BackupRows.plantUploadedSessions(5, of: room, in: &txn) }
            let unlocked = try await scenario.unlock(identity.recoveryKey)
            let id = try await device.start(try PreparedIdentityOperation.resetBackup(.restoreFirst, defaultKey: unlocked))
            let restores = device.jobs.restores
            let adoptions = device.jobs.adoptions
            let before = try await scenario.driver.send("get_backup_version").member("version").decode(Int64.self, at: "count")

            // Act
            async let ended = device.drive(id)
            let restored = try await Deadline.await(.seconds(90), "the reset asks for a restore") { await restores.first { _ in true } }
            try await device.write { txn throws(StoreFailure) in try BackupRows.finishRestore(of: old, in: &txn) }
            let adopted = try await Deadline.await(.seconds(90), "the reset adopts a new version") { await adoptions.first { $0 != old } }
            try await device.write { txn throws(StoreFailure) in try BackupRows.markAllUploaded(in: &txn) }
            let outcome = try await ended
            let status = try await device.status(id)

            // Assert
            let current = try await scenario.driver.send("get_backup_version").member("version").decode(String.self, at: "version")
            #expect(before == 5)
            #expect(restored == old)
            #expect(status != .ended(.consentRequired))
            #expect(outcome == .succeeded || outcome == .removed)
            #expect(current != old.rawValue)
            #expect(adopted?.rawValue == current)
            #expect(device.jobs.recorded.last == .adopted(try BackupVersionID(current)))
        }
    }

    /// C73: the old version holds five keys the restore cannot bring into the store (the double's restore stores
    /// none): `resetBackup` without consent ends `consentRequired` naming the server's count, five, and replaces
    /// nothing: no version adopted, the old version still current, its five keys still there.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func resetBackupWithKeysOnlyOnTheServerAsksConsentNamingTheCount() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try await scenario.enableBackup(identity)
            try await Self.uploadServerOnlyKeys(5, to: old, in: scenario)
            let device = scenario.device
            let unlocked = try await scenario.unlock(identity.recoveryKey)
            let id = try await device.start(try PreparedIdentityOperation.resetBackup(.restoreFirst, defaultKey: unlocked))
            let restores = device.jobs.restores
            let callsBefore = device.jobs.recorded.count

            // Act
            async let ended = device.drive(id)
            _ = try await Deadline.await(.seconds(90), "the reset asks for a restore") { await restores.first { _ in true } }
            try await device.write { txn throws(StoreFailure) in try BackupRows.finishRestore(of: old, in: &txn) }
            _ = try await ended
            let status = try await device.status(id)
            let consent = try await device.store.read { txn throws(StoreFailure) in try IdentityOperations.consentRequest(of: id, in: txn) }

            // Assert
            let current = try await scenario.driver.send("get_backup_version").member("version")
            #expect(status == .ended(.consentRequired))
            #expect(consent == .keysAtRisk(5))
            #expect(try current.decode(String.self, at: "version") == old.rawValue)
            #expect(try current.decode(Int64.self, at: "count") == 5)
            #expect(device.jobs.recorded.dropFirst(callsBefore).allSatisfy { $0 == .restoreStarted(old) })
        }
    }

    /// C73: the consent names fewer keys than the server now holds (four of five): `resetBackup` ends
    /// `consentRequired` again with the server's count and replaces nothing; a consent naming all five replaces the
    /// version.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func resetBackupConsentCoversOnlyTheCountItNamed() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try await scenario.enableBackup(identity)
            try await Self.uploadServerOnlyKeys(5, to: old, in: scenario)
            let device = scenario.device
            let unlocked = try await scenario.unlock(identity.recoveryKey)
            let short = try await device.start(try PreparedIdentityOperation.resetBackup(.acceptedLoss(keysAtRisk: 4), defaultKey: unlocked))

            // Act
            _ = try await device.drive(short)
            let shortStatus = try await device.status(short)
            let shortConsent = try await device.store.read { txn throws(StoreFailure) in try IdentityOperations.consentRequest(of: short, in: txn) }
            let between = try await scenario.driver.send("get_backup_version").member("version").decode(String.self, at: "version")
            let full = try await device.start(try PreparedIdentityOperation.resetBackup(.acceptedLoss(keysAtRisk: 5), defaultKey: unlocked))
            let fullOutcome = try await device.drive(full)
            let after = try await scenario.driver.send("get_backup_version").member("version").decode(String.self, at: "version")

            // Assert
            #expect(shortStatus == .ended(.consentRequired))
            #expect(shortConsent == .keysAtRisk(5))
            #expect(between == old.rawValue)
            #expect(fullOutcome == .succeeded || fullOutcome == .removed)
            #expect(after != old.rawValue)
        }
    }

    /// The room every key the driver uploads belongs to.
    private static let backupRoom = "!backup:fabric.test"

    /// Uploads `count` keys no Fabric device holds into `version` as alice's other device.
    private static func uploadServerOnlyKeys(_ count: Int64, to version: BackupVersionID, in scenario: IdentityScenario) async throws {
        try await uploadKeys(count, to: version, in: scenario)
    }

    /// Uploads `count` keys of `backupRoom`, named `session000000` onwards, into `version`.
    private static func uploadKeys(_ count: Int64, to version: BackupVersionID, in scenario: IdentityScenario) async throws {
        let current = try await scenario.driver.send("get_backup_version").member("version")
        let publicKey = try current.member("auth_data").decode(String.self, at: "public_key")
        try await scenario.driver.send(
            "upload_backup_keys",
            ["version": .string(version.rawValue), "public_key": .string(publicKey), "count": .number(JSONNumber(count)), "room": .string(backupRoom)])
    }
}
