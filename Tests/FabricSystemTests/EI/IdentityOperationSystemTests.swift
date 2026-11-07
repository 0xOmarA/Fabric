import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// EI's identity operations and key backup end to end (EI 1.12, 1.27, 1.28; C67, C71, C73, backup row 7) on a
/// `ProcessRig`: real `FabricHost` processes on manual clocks against tuwunel, whose identity, secret-storage and
/// backup endpoints are the subject, judged by EI's independent checker and the server's backup endpoints. The
/// operations are started through the host's `identity` control line, which answers the operation's outcome and, for
/// operations that make one, the new secret-storage key (`key`, unpadded Base64). Every reading of the server follows
/// a settle of the rig, which waits for every request the hosts sent; the decision rules are in process
/// (`CrossSigningReadinessTests`, `BackupOperationTests`, `IdentityResetCrashTests`).
@Suite(.scratchDirectory)
struct IdentityOperationSystemTests {
    /// EI 1.12's `crossSigningReady` item on a fresh account, owned by either role: nobody starts an identity
    /// operation, yet once the rig settled the owner has bootstrapped cross-signing silently: the server lists a master
    /// key and this device signed by the published self-signing key, and the owner's checklist records the item done.
    /// The owner signs this device only once its keys are published (`fix-xsign-bootstrap`), so the signature the server
    /// holds is of keys it holds.
    @Test(arguments: BootstrapOwner.allCases)
    func freshAccountBootstrapsCrossSigningWithoutTheUser(owner: BootstrapOwner) async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let host = try await rig.launch(owner.role)
            let account = try await rig.signIn("silent", through: host)
            _ = try await host.waitForOwning(account.key)

            // Act
            try await rig.settle()
            let after = try await PublishedIdentity.of(account, on: rig.tenant)
            let item = try await host.checklistState(of: "crossSigningReady", account: account.key)

            // Assert
            #expect(after.master != nil)
            #expect(after.deviceSigned)
            #expect(item == "done")
        }
    }

    /// C73: two devices of the user (two accounts of one root) enable the backup at the same moment: the server ends with
    /// exactly one backup version, and both devices use it: each operation ends `succeeded` (the loser adopted the
    /// winner's version instead of failing after deleting its own) and each store holds that one version.
    @Test func simultaneousBackupEnableYieldsOneVersion() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let app = try await rig.launch(.app)
            let first = try await rig.signIn("twodevices", through: app)
            _ = try await app.waitForOwning(first.key)
            try await app.setUpRecovery(first, in: rig)
            let second = try await rig.signIn(try await TenantLogin.newDevice(of: first.user, on: rig.tenant), through: app)
            _ = try await app.waitForOwning(second.key)
            try await rig.settle()

            // Act
            async let enableFirst = app.identity("enableBackup", account: first)
            async let enableSecond = app.identity("enableBackup", account: second)
            let answers = [try await enableFirst, try await enableSecond]
            try await rig.settle()
            let versions = try await BackupVersions.all(of: first.user, on: rig.tenant)
            let outcomes = try answers.map { try $0.decode(String.self, at: "outcome") }
            let stored = answers.map { try? $0.decode(String.self, at: "version") }
            let reasons = answers.map { (try? $0.decode(String.self, at: "reason")) ?? "none" }

            // Assert
            #expect(versions.count == 1)
            #expect(outcomes == ["succeeded", "succeeded"], "reasons \(reasons)")
            #expect(stored == [versions.first, versions.first])
        }
    }

    /// C73: the backup holds five keys no Fabric device has: another device of the user (a second session that runs no
    /// Fabric code) uploaded vodozemac sessions into the current version, and the app's own store lists none of them.
    /// `resetBackup` either restores them first (the new version then holds each of them, and at least every key the
    /// old one held) or asks for consent naming how many keys would be lost (the server's count) and replaces nothing.
    @Test func resetWithServerOnlyKeysRestoresFirstOrNamesCount() async throws {
        try await ProcessRig.with { rig in
            try await HandoverCryptoPeer.with(in: rig) { bob in
                // Arrange
                let app = try await rig.launch(.app)
                let account = try await rig.signIn("serveronly", through: app)
                _ = try await app.waitForOwning(account.key)
                try await app.setUpRecovery(account, in: rig)
                try await app.succeededIdentity("enableBackup", account: account)
                try await rig.settle()
                let room = try await rig.sharedRoom(account, with: bob)
                let other = try await TenantLogin.newDevice(of: account.user, on: rig.tenant)
                let serverOnly = try await ServerOnlyKeys.upload(5, in: room, of: account.user, as: other, on: rig.tenant)
                try await rig.settle()
                let local = try await BackupRig.localSessions(of: account, through: app)
                let oldVersion = try await BackupVersions.current(of: account.user, on: rig.tenant)
                let before = try await BackupVersions.keyCount(of: account.user, on: rig.tenant)

                // Act
                let answer = try await app.identity("resetBackup", account: account)
                try await rig.settle()
                let outcome = try answer.decode(String.self, at: "outcome")
                let named = try? answer.decode(Int64.self, at: "serverOnlyKeys")
                let newVersion = try await BackupVersions.current(of: account.user, on: rig.tenant)
                let after = try await BackupVersions.keyCount(of: account.user, on: rig.tenant)
                let backed = try await BackupVersions.sessions(of: account.user, in: room, on: rig.tenant)
                let restoredFirst = outcome == "succeeded" && newVersion != oldVersion && serverOnly.isSubset(of: backed) && after >= before
                let namedCount = outcome == "consentRequired" && named == before && newVersion == oldVersion && after == before

                // Assert
                #expect(serverOnly.count == 5)
                #expect(local.isDisjoint(with: serverOnly))
                #expect(before >= 5)
                #expect(
                    restoredFirst || namedCount,
                    "outcome \(outcome), named \(String(describing: named)), versions \(String(describing: oldVersion)) to \(String(describing: newVersion)), \(before) to \(after) keys"
                )
            }
        }
    }

    /// Backup row 7: with the backup enabled, nio sends eight encrypted messages under four Megolm sessions (a new one
    /// before messages 0, 2, 4 and 6), the first four while the app owns and the last four while only the agent runs:
    /// once each half is applied and the rig settled, every inbound session the owner holds is in the server's backup,
    /// those of both legs included (weaker oracle: the backup's session list at tuwunel, not a vodozemac decryption of
    /// each session).
    @Test func allSessionsReachBackupIncludingAgentOnly() async throws {
        try await ProcessRig.with { rig in
            try await HandoverCryptoPeer.with(in: rig) { bob in
                // Arrange
                let agent = try await rig.launch(.agent)
                try await rig.settle()
                let app = try await rig.launch(.app)
                let account = try await rig.signIn("backupall", through: app)
                let appGeneration = try await app.waitForOwning(account.key)
                try await app.setUpRecovery(account, in: rig)
                try await app.succeededIdentity("enableBackup", account: account)
                try await rig.settle()
                let room = try await rig.sharedRoom(account, with: bob)

                // Act
                try await BackupRig.send(4, from: bob, to: room, startingAt: 0, account: account, through: app, in: rig)
                try await rig.settle()
                let heldByTheApp = try await BackupRig.localSessions(of: account, through: app)
                try await app.quit()
                _ = try await agent.waitForOwning(account.key, after: appGeneration)
                try await BackupRig.send(4, from: bob, to: room, startingAt: 4, account: account, through: agent, in: rig)
                try await rig.settle()
                let local = try await BackupRig.localSessions(of: account, through: agent)
                let backed = try await BackupVersions.sessions(of: account.user, in: room, on: rig.tenant)

                // Assert
                #expect(heldByTheApp.count == 2)
                #expect(local.count == 4)
                #expect(heldByTheApp.isSubset(of: local))
                #expect(local.isSubset(of: backed))
            }
        }
    }

    /// C71, the identity setup chain end to end: a fresh account's owner bootstraps cross-signing silently, the user
    /// sets up recovery and enables the backup, nio's five sessions reach it, and `resetBackup` runs while the listener
    /// holds the new version's key uploads: the old backup key stays in secret storage (`m.megolm_backup.v1` under the
    /// default key still derives the old version's public key) until the new version holds every key; once the uploads
    /// go through, the secret holds the new version's key, the new version holds every session the old one held, and
    /// the checker finds the configuration consistent. Replaces
    /// `resetBackupKeepsOldKeyInSecretStorageUntilNewVersionHoldsEveryKey`, which polled the proxy's holds on wall time.
    @Test func backupResetKeepsTheOldKeyUntilTheNewVersionHoldsEveryKeyInRig() async throws {
        try await ProcessRig.with { rig in
            try await HandoverCryptoPeer.with(in: rig) { bob in
                // Arrange
                let app = try await rig.launch(.app)
                let account = try await rig.signIn("rebackup", through: app)
                _ = try await app.waitForOwning(account.key)
                let recovery = try await app.setUpRecovery(account, in: rig)
                try await app.succeededIdentity("enableBackup", account: account)
                try await rig.settle()
                let room = try await rig.sharedRoom(account, with: bob)
                try await BackupRig.send(5, from: bob, to: room, startingAt: 0, rotatingEvery: 1, account: account, through: app, in: rig)
                try await rig.settle()
                let oldPublic = try await BackupVersions.publicKey(of: account.user, on: rig.tenant)
                let oldSessions = try await BackupVersions.sessions(of: account.user, in: room, on: rig.tenant)
                let held = try await app.listener.addRule(ProxyMatch(method: .put, path: "^/_matrix/client/v3/room_keys/keys"), .hold(name: "c71", until: .release))

                // Act
                async let reset = app.identity("resetBackup", account: account)
                _ = try await app.listener.awaitPending(.holdsNamed("c71"), .atLeast(1))
                let during = try await IdentityChecker.with(account.user, on: rig.tenant) { checker in try await checker.opened(with: recovery) }
                try await app.listener.removeRule(held)
                _ = try await app.listener.release(name: "c71")
                let resetOutcome = try await reset.decode(String.self, at: "outcome")
                try await rig.settle()
                let newPublic = try await BackupVersions.publicKey(of: account.user, on: rig.tenant)
                let newSessions = try await BackupVersions.sessions(of: account.user, in: room, on: rig.tenant)
                let after = try await IdentityChecker.with(account.user, on: rig.tenant) { checker in
                    AfterReset(opened: try await checker.opened(with: recovery), verdict: try await checker.check(keys: [recovery]))
                }

                // Assert
                #expect(oldSessions.count == 5)
                #expect(resetOutcome == "succeeded")
                #expect(during["m.megolm_backup.v1"] == oldPublic)
                #expect(oldPublic != newPublic)
                #expect(oldSessions.isSubset(of: newSessions))
                #expect(after.opened["m.megolm_backup.v1"] == newPublic)
                #expect(after.verdict.consistent, "\(after.verdict.problems)")
            }
        }
    }
}

/// What the checker read after a backup reset.
struct AfterReset: Sendable {
    /// The public keys the recovery key's secrets derive, by secret name.
    let opened: [String: String]
    /// The checker's verdict.
    let verdict: IdentityVerdict
}

/// The role that owns the account whose cross-signing is bootstrapped.
enum BootstrapOwner: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The app.
    case app
    /// The agent.
    case agent

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The host role.
    var role: HostRoleArgument {
        switch self {
        case .app: .app
        case .agent: .agent
        }
    }
}

/// The backup scenarios' steps on a `ProcessRig`.
enum BackupRig {
    /// nio sends `count` messages into `room` (`backup-row7 <n>` from `start`), a new Megolm session before every
    /// `rotatingEvery`-th, and each is applied by `host`, `account`'s owner (`ProcessRig.applied`).
    static func send(
        _ count: Int, from bob: NioPeer, to room: RoomId, startingAt start: Int, rotatingEvery period: Int = 2, account: SystemAccount,
        through host: ProcessRigHost, in rig: ProcessRig
    ) async throws {
        for index in start..<(start + count) {
            if index.isMultiple(of: period) {
                _ = try await bob.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
            }
            let event = try await bob.sendText(BurstText.text("backup-row7", index), to: room)
            _ = try await rig.applied(event, account: account, through: host)
        }
    }

    /// The inbound Megolm sessions `account`'s store holds, as `host` reads them.
    static func localSessions(of account: SystemAccount, through host: some HostEndpoint) async throws -> Set<String> {
        Set(try await host.probe("megolmSessions", account: account.key).member("sessions").elements().map { try $0.decode(String.self, at: "session") })
    }
}

/// A password login of another device of a tenant's user, made at the server directly: a client that runs no Fabric
/// code.
enum TenantLogin {
    /// Logs a new device of `user` in at `tenant`'s server; returns the user with that device and its token.
    static func newDevice(of user: TestAccount, on tenant: TestTenant) async throws -> TestAccount {
        let response = try await tenant.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(user.userID.rawValue)],
                    "password": .string(user.password), "initial_device_display_name": "second session",
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login")
        let root = try response.document().root
        return TestAccount(
            userID: user.userID, deviceID: try root.decode(DeviceId.self, at: "device_id"), accessToken: try root.decode(String.self, at: "access_token"),
            password: user.password)
    }
}

extension BackupVersions {
    /// The current version's public key (`auth_data.public_key`).
    static func publicKey(of user: TestAccount, on tenant: TestTenant) async throws -> String {
        try await tenant.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/room_keys/version"), as: user)
            .requiring(status: 200..<300, path: "room_keys/version").document().root.member("auth_data").decode(String.self, at: "public_key")
    }

    /// Every version the server holds for `user`, probing every number up to the current version's: tuwunel numbers
    /// versions from one counter shared with its other records, so a user's versions are neither 1, 2, … nor
    /// consecutive, and none is above the current (newest) one.
    static func all(of user: TestAccount, on tenant: TestTenant) async throws -> [String] {
        guard let current = try await current(of: user, on: tenant), let newest = Int(current) else {
            return []
        }
        var versions: [String] = []
        for number in 1...newest {
            let response = try await tenant.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/room_keys/version/\(number)"), as: user)
            if response.status == 200 {
                versions.append(String(number))
            }
        }
        return versions
    }

    /// The current version's key count.
    static func keyCount(of user: TestAccount, on tenant: TestTenant) async throws -> Int64 {
        try await tenant.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/room_keys/version"), as: user)
            .requiring(status: 200..<300, path: "room_keys/version").document().root.decode(Int64.self, at: "count")
    }

    /// The session IDs the current version holds for `room`.
    static func sessions(of user: TestAccount, in room: RoomId, on tenant: TestTenant) async throws -> Set<String> {
        guard let version = try await current(of: user, on: tenant) else {
            return []
        }
        let response = try await tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/room_keys/keys/\(room.rawValue)", query: ["version": version]), as: user)
        guard response.status == 200 else {
            return []
        }
        return Set(try response.document().root.member("sessions").members().map(\.key.rawValue))
    }
}
