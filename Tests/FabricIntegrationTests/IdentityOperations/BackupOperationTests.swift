import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricWork
import Foundation
import Testing

/// `enableBackup` and `resetBackup` against tuwunel with the backup jobs as a double (EI 1.27; the variants with
/// the real jobs are W11.6's).
extension IdentityOperationTests {
    /// `resetBackup` without consent asks the backup jobs to restore the old version and waits on their rows; once
    /// the restore finished it creates a new version signed by the master key, adopts it, writes its key under
    /// the default key in place of the old one, and only then deletes the old version: the server's version is
    /// the new one, the old one is gone, and the checker finds the new version signed and opened by the key in
    /// secret storage.
    @Test
    func resetBackupRestoresFirstThenReplacesKeyAndVersion() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try await scenario.enableBackup(identity)
            let unlocked = try await scenario.unlock(identity.recoveryKey)
            let id = try await scenario.device.start(try PreparedIdentityOperation.resetBackup(.restoreFirst, defaultKey: unlocked))
            let device = scenario.device

            // Act
            async let ended = device.drive(id, stimulus: .testCommits)
            var restores = device.jobs.restores.makeAsyncIterator()
            let restored = await restores.next()
            try await device.write { txn throws(StoreFailure) in try BackupRows.finishRestore(of: old, in: &txn) }
            let outcome = try await ended

            // Assert
            let current = try await scenario.driver.send("get_backup_version").member("version").decode(String.self, at: "version")
            let oldVersion = try await scenario.server.request(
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
    @Test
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
            async let ended = device.drive(id, stimulus: .testCommits)
            let restored = await NamedWait.until("the reset asks for a restore") { await restores.first { _ in true } }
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
    /// the server, and replaces the version without asking: the first thing it does after the restore is adopting a
    /// new version, not ending (a keys-held check that asks for consent wrongly ends the operation there, which the
    /// race between the adoption and the journal's end reports at once), and it finishes with that version current
    /// (the test plays the upload job once the new version is adopted, so the reset's wait for it to hold every key
    /// ends).
    @Test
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
            async let ended = device.drive(id, stimulus: .testCommits)
            let restored = await NamedWait.until("the reset asks for a restore") { await restores.first { _ in true } }
            try await device.write { txn throws(StoreFailure) in try BackupRows.finishRestore(of: old, in: &txn) }
            let move = await NamedWait.until("the reset adopts a new version or ends") {
                await ResetMove.first(of: id, adoptingOtherThan: old, adoptions: adoptions, on: device)
            }
            try await device.write { txn throws(StoreFailure) in try BackupRows.markAllUploaded(in: &txn) }
            let outcome = try await ended
            let status = try await device.status(id)

            // Assert
            let current = try await scenario.driver.send("get_backup_version").member("version").decode(String.self, at: "version")
            #expect(before == 5)
            #expect(restored == old)
            #expect(move == .adopted(try BackupVersionID(current)))
            #expect(status != .ended(.consentRequired))
            #expect(outcome == .succeeded || outcome == .removed)
            #expect(current != old.rawValue)
            #expect(device.jobs.recorded.last == .adopted(try BackupVersionID(current)))
        }
    }

    /// C73: the old version holds five keys the restore cannot bring into the store (the double's restore stores
    /// none): `resetBackup` without consent ends `consentRequired` naming the server's count, five, and replaces
    /// nothing: no version adopted, the old version still current, its five keys still there.
    @Test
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
            async let ended = device.drive(id, stimulus: .testCommits)
            _ = await NamedWait.until("the reset asks for a restore") { await restores.first { _ in true } }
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
    @Test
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

    /// C73, EI 1.27 "Creating a version": alice's other device creates its version just after Fabric's create, so
    /// Fabric's read-back finds the other version current and Fabric loses; the other device stores the winner's key
    /// in `m.megolm_backup.v1` only after Fabric's first read of that document (the order in which two devices
    /// enabling the backup at once run their steps). Fabric reads the document again, adopts the winner's version
    /// and key, and ends `succeeded`: its own version deleted, the winner's the only one, this device holding the
    /// winner's key.
    @Test
    func enableBackupLosingToAWinnerThatStoresItsKeyLaterAdoptsTheWinner() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let keyId = try #require(try await scenario.checker.check(keys: [identity.keyBase64]).defaultKey)
            let device = scenario.device
            let winner = Recorded<WinnerBackup>()
            device.sender.after(RequestMatch(.postRoomKeysVersion)) {
                winner.record(try WinnerBackup(try await scenario.driver.send("create_backup")))
            }
            device.sender.after(RequestMatch(.getAccountData, targetContains: "m.megolm_backup.v1")) {
                let created = try WinnerBackup.recorded(in: winner)
                try await scenario.driver.send(
                    "store_secret",
                    ["name": "m.megolm_backup.v1", "key_id": .string(keyId), "key": .string(identity.keyBase64), "secret": .string(created.privateKey)])
            }
            let unlocked = try await scenario.unlock(identity.recoveryKey)
            let advanced = device.advances.count

            // Act
            let run = try await device.perform(try PreparedIdentityOperation.enableBackup(defaultKey: unlocked))
            let outcome = try await scenario.settled(run)
            let status = try await device.status(run.id)

            // Assert
            let created = try #require(winner.first)
            let current = try await scenario.driver.send("get_backup_version").member("version").decode(String.self, at: "version")
            let held = try await device.heldKeys()
            #expect(outcome == .succeeded)
            #expect(status == .ended(.succeeded))
            #expect(current == created.version)
            #expect(device.jobs.recorded.last == .adopted(try BackupVersionID(created.version)))
            #expect(held[.backupDecryption] == created.publicKey)
            #expect(device.sender.requests.filter { $0.operation == .postRoomKeysVersion }.count == 1)
            #expect(device.sender.requests.filter { $0.operation == .deleteRoomKeysVersion }.count == 1)
            #expect(device.advances.since(advanced) == [ClockAdvance(label: OutcomeDriver.backupRowsBound, after: WinnerKeyWait.standard.pause)])
            #expect(device.sender.hookFailures == [])
        }
    }

    /// C73, EI 1.27: alice's other device creates its version just before Fabric's first read of the current version,
    /// and stores its key only after Fabric's first read of `m.megolm_backup.v1` (the other order of two devices
    /// enabling the backup at once): Fabric creates nothing, reads the document again, adopts the other device's
    /// version and key, and ends `succeeded` with that version the only one.
    @Test
    func enableBackupFindingAVersionJustCreatedElsewhereAdoptsItOnceItsKeyIsStored() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let keyId = try #require(try await scenario.checker.check(keys: [identity.keyBase64]).defaultKey)
            let device = scenario.device
            let existing = Recorded<WinnerBackup>()
            device.sender.before(RequestMatch(.getRoomKeysVersionCurrent)) {
                existing.record(try WinnerBackup(try await scenario.driver.send("create_backup")))
            }
            device.sender.after(RequestMatch(.getAccountData, targetContains: "m.megolm_backup.v1")) {
                let created = try WinnerBackup.recorded(in: existing)
                try await scenario.driver.send(
                    "store_secret",
                    ["name": "m.megolm_backup.v1", "key_id": .string(keyId), "key": .string(identity.keyBase64), "secret": .string(created.privateKey)])
            }
            let unlocked = try await scenario.unlock(identity.recoveryKey)
            let advanced = device.advances.count

            // Act
            let run = try await device.perform(try PreparedIdentityOperation.enableBackup(defaultKey: unlocked))
            let outcome = try await scenario.settled(run)
            let status = try await device.status(run.id)

            // Assert
            let created = try #require(existing.first)
            let current = try await scenario.driver.send("get_backup_version").member("version").decode(String.self, at: "version")
            let held = try await device.heldKeys()
            #expect(outcome == .succeeded)
            #expect(status == .ended(.succeeded))
            #expect(current == created.version)
            #expect(device.jobs.recorded.last == .adopted(try BackupVersionID(created.version)))
            #expect(held[.backupDecryption] == created.publicKey)
            #expect(device.sender.requests.filter { $0.operation == .postRoomKeysVersion || $0.operation == .deleteRoomKeysVersion } == [])
            #expect(device.advances.since(advanced) == [ClockAdvance(label: OutcomeDriver.backupRowsBound, after: WinnerKeyWait.standard.pause)])
            #expect(device.sender.hookFailures == [])
        }
    }

    /// C73, EI 1.27: Fabric's version wins its read-back, then alice's other device, which read no version before
    /// Fabric's existed, creates a later one: Fabric's read before adopting its own version finds the later one current,
    /// so Fabric deletes its own, writes no key, waits for the other device's key (stored after Fabric's first read of
    /// `m.megolm_backup.v1`) and adopts that version; one version remains.
    @Test
    func enableBackupWhoseVersionIsSupersededBeforeAdoptionYieldsToTheLaterVersion() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let keyId = try #require(try await scenario.checker.check(keys: [identity.keyBase64]).defaultKey)
            let device = scenario.device
            let later = Recorded<WinnerBackup>()
            device.sender.after(RequestMatch(.postRoomKeysVersion)) {
                device.sender.after(RequestMatch(.getRoomKeysVersionCurrent)) {
                    later.record(try WinnerBackup(try await scenario.driver.send("create_backup")))
                }
            }
            device.sender.after(RequestMatch(.getAccountData, targetContains: "m.megolm_backup.v1")) {
                try await Self.storeKey(of: try WinnerBackup.recorded(in: later), keyId: keyId, identity: identity, in: scenario)
            }
            let unlocked = try await scenario.unlock(identity.recoveryKey)
            let advanced = device.advances.count

            // Act
            let run = try await device.perform(try PreparedIdentityOperation.enableBackup(defaultKey: unlocked))
            let outcome = try await scenario.settled(run)

            // Assert
            let winner = try #require(later.first)
            let current = try await scenario.driver.send("get_backup_version").member("version").decode(String.self, at: "version")
            let held = try await device.heldKeys()
            #expect(outcome == .succeeded)
            #expect(current == winner.version)
            #expect(device.jobs.recorded.last == .adopted(try BackupVersionID(winner.version)))
            #expect(held[.backupDecryption] == winner.publicKey)
            #expect(device.sender.requests.filter { $0.operation == .deleteRoomKeysVersion }.count == 1)
            #expect(device.sender.requests.filter { $0.operation == .setAccountData && $0.target.contains("m.megolm_backup.v1") } == [])
            #expect(device.advances.since(advanced) == [ClockAdvance(label: OutcomeDriver.backupRowsBound, after: WinnerKeyWait.standard.pause)])
            #expect(device.sender.hookFailures == [])
        }
    }

    /// C73, EI 1.27: alice's other device creates its later version only after Fabric adopted its own (Fabric's read
    /// before adoption still found its own current): Fabric stores its key, its read after the write finds the later
    /// version current, so Fabric deletes its own version and adopts the later one with the key the other device
    /// stores once Fabric's delete is answered; one version remains, opened by secret storage (the other device did
    /// not sign its version with the master key, the one problem the checker may name).
    @Test
    func enableBackupWhoseVersionIsSupersededAfterItsKeyWriteYieldsToTheLaterVersion() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let keyId = try #require(try await scenario.checker.check(keys: [identity.keyBase64]).defaultKey)
            let device = scenario.device
            let later = Recorded<WinnerBackup>()
            device.sender.after(RequestMatch(.postRoomKeysVersion)) {
                device.sender.after(RequestMatch(.getRoomKeysVersionCurrent)) {
                    device.sender.after(RequestMatch(.getRoomKeysVersionCurrent)) {
                        later.record(try WinnerBackup(try await scenario.driver.send("create_backup")))
                    }
                }
            }
            device.sender.after(RequestMatch(.deleteRoomKeysVersion)) {
                try await Self.storeKey(of: try WinnerBackup.recorded(in: later), keyId: keyId, identity: identity, in: scenario)
            }
            let unlocked = try await scenario.unlock(identity.recoveryKey)
            let advanced = device.advances.count

            // Act
            let run = try await device.perform(try PreparedIdentityOperation.enableBackup(defaultKey: unlocked))
            let outcome = try await scenario.settled(run)

            // Assert
            let winner = try #require(later.first)
            let current = try await scenario.driver.send("get_backup_version").member("version").decode(String.self, at: "version")
            let report = try await scenario.checker.check(keys: [identity.keyBase64])
            let held = try await device.heldKeys()
            #expect(outcome == .succeeded)
            #expect(current == winner.version)
            #expect(device.jobs.recorded.last == .adopted(try BackupVersionID(winner.version)))
            #expect(held[.backupDecryption] == winner.publicKey)
            #expect(device.sender.requests.filter { $0.operation == .setAccountData && $0.target.contains("m.megolm_backup.v1") }.count == 1)
            #expect(device.sender.requests.filter { $0.operation == .deleteRoomKeysVersion }.count == 1)
            #expect(report.problems.filter { !$0.contains("not signed by the published master key") } == [], "\(report.problems)")
            #expect(report.backup?.version == current)
            #expect(device.advances.since(advanced) == [ClockAdvance(label: OutcomeDriver.backupRowsBound, after: WinnerKeyWait.standard.pause)])
            #expect(device.sender.hookFailures == [])
        }
    }

    /// EI 1.27: Fabric's version wins, and right after Fabric's key write was read back another device overwrites the
    /// copy under the default key with a key that opens no version (as a device that lost late does before it reads
    /// the later version): Fabric's read after the write finds its version current but not opened by secret storage,
    /// stores its key again, and ends `succeeded` with secret storage opening the one version.
    @Test
    func enableBackupWhoseKeyIsOverwrittenAfterItsReadBackStoresItAgain() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let keyId = try #require(try await scenario.checker.check(keys: [identity.keyBase64]).defaultKey)
            let device = scenario.device
            var generator = SystemRandomNumberGenerator()
            let stray = Data((0..<32).map { _ in UInt8.random(in: 0...255, using: &generator) }).base64EncodedString().replacingOccurrences(of: "=", with: "")
            device.sender.after(RequestMatch(.setAccountData, targetContains: "m.megolm_backup.v1")) {
                device.sender.after(RequestMatch(.getAccountData, targetContains: "m.megolm_backup.v1")) {
                    try await scenario.driver.send(
                        "store_secret",
                        ["name": "m.megolm_backup.v1", "key_id": .string(keyId), "key": .string(identity.keyBase64), "secret": .string(stray)])
                }
            }
            let unlocked = try await scenario.unlock(identity.recoveryKey)

            // Act
            let run = try await device.perform(try PreparedIdentityOperation.enableBackup(defaultKey: unlocked))
            let outcome = try await scenario.settled(run)

            // Assert
            let current = try await scenario.driver.send("get_backup_version").member("version").decode(String.self, at: "version")
            let report = try await scenario.checker.check(keys: [identity.keyBase64])
            #expect(outcome == .succeeded)
            #expect(device.jobs.recorded.last == .adopted(try BackupVersionID(current)))
            #expect(device.sender.requests.filter { $0.operation == .setAccountData && $0.target.contains("m.megolm_backup.v1") }.count == 2)
            #expect(report.consistent, "\(report.problems)")
            #expect(report.backup?.version == current)
            #expect(device.sender.hookFailures == [])
        }
    }

    /// The other device stores `backup`'s key under `keyId` as `m.megolm_backup.v1`, replacing the document.
    private static func storeKey(of backup: WinnerBackup, keyId: String, identity: EstablishedIdentity, in scenario: IdentityScenario) async throws {
        try await scenario.driver.send(
            "store_secret",
            ["name": "m.megolm_backup.v1", "key_id": .string(keyId), "key": .string(identity.keyBase64), "secret": .string(backup.privateKey)])
    }

    /// EI 1.27: Fabric loses to a version whose key the other device never stores: Fabric reads `m.megolm_backup.v1`
    /// exactly as often as its wait allows (three reads here), then ends `backupKeyUnavailable` without adopting
    /// anything, its own losing version deleted and the winner's left current.
    @Test
    func enableBackupLosingToAWinnerWhoseKeyNeverArrivesEndsAfterItsLastRead() async throws {
        try await IdentityScenario.with(winnerKeyWait: WinnerKeyWait(pause: .milliseconds(200), looks: 3)) { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let device = scenario.device
            let winner = Recorded<WinnerBackup>()
            device.sender.after(RequestMatch(.postRoomKeysVersion)) {
                winner.record(try WinnerBackup(try await scenario.driver.send("create_backup")))
            }
            let unlocked = try await scenario.unlock(identity.recoveryKey)
            let callsBefore = device.jobs.recorded.count
            let mark = device.sender.requests.count
            let advanced = device.advances.count

            // Act
            let run = try await device.perform(try PreparedIdentityOperation.enableBackup(defaultKey: unlocked))
            let status = try await device.status(run.id)

            // Assert
            let created = try #require(winner.first)
            let current = try await scenario.driver.send("get_backup_version").member("version").decode(String.self, at: "version")
            let reads = device.sender.requests.dropFirst(mark).filter { $0.operation == .getAccountData && $0.target.contains("m.megolm_backup.v1") }
            #expect(status == .ended(.backupKeyUnavailable))
            #expect(reads.count == 3)
            #expect(current == created.version)
            #expect(device.jobs.recorded.count == callsBefore)
            #expect(device.advances.since(advanced) == Array(repeating: ClockAdvance(label: OutcomeDriver.backupRowsBound, after: .milliseconds(200)), count: 2))
            #expect(device.sender.hookFailures == [])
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

/// The version alice's other device created, as `identity_driver.py create_backup` reports it.
struct WinnerBackup: Sendable {
    /// The version.
    let version: String
    /// Its private key, unpadded Base64.
    let privateKey: String
    /// Its public key, unpadded Base64.
    let publicKey: String

    /// Reads the driver's answer.
    init(_ result: JSONView) throws {
        version = try result.decode(String.self, at: "version")
        privateKey = try result.decode(String.self, at: "private_key")
        publicKey = try result.decode(String.self, at: "public_key")
    }

    /// The version a hook recorded earlier, or a failure the test reports through `hookFailures`.
    static func recorded(in record: Recorded<WinnerBackup>) throws -> WinnerBackup {
        guard let first = record.first else {
            throw WinnerBackupError.notCreated
        }
        return first
    }
}

/// Why a hook found no winning version.
enum WinnerBackupError: Error {
    /// The other device's create had not run.
    case notCreated
}

/// What `resetBackup` did first once its restore finished: adopted a new version, or ended (a `consentRequired`
/// it should not have asked for, or any other end before the adoption).
enum ResetMove: Sendable, Equatable {
    /// It adopted this version.
    case adopted(BackupVersionID)
    /// Its journal ended this way.
    case ended(IdentityOperationStatus)

    /// The first of the two: an adoption in `adoptions` of a version other than `old`, or the end of operation `id`'s
    /// journal, which every commit of `device`'s store is checked for; `nil` when neither can happen any more.
    static func first(
        of id: IntentID, adoptingOtherThan old: BackupVersionID, adoptions: AsyncStream<BackupVersionID>, on device: IdentityDevice
    ) async -> ResetMove? {
        let subscription = device.store.feed.subscribeToEveryCommit()
        return await withTaskGroup(of: ResetMove?.self) { group in
            group.addTask {
                await adoptions.first { $0 != old }.map { .adopted($0) }
            }
            group.addTask {
                var wakeups = subscription.wakeups.makeAsyncIterator()
                repeat {
                    _ = subscription.drain()
                    if let status = try? await device.status(id), case .ended = status {
                        return .ended(status)
                    }
                } while await wakeups.next() != nil
                return nil
            }
            for await move in group {
                if let move {
                    group.cancelAll()
                    return move
                }
            }
            return nil
        }
    }
}
